import { createPrivateKey, sign } from 'node:crypto';
import { readFile } from 'node:fs/promises';
import { pathToFileURL } from 'node:url';
import { setTimeout as sleep } from 'node:timers/promises';

const api = 'https://api.appstoreconnect.apple.com';
const locale = 'en-US';
const localizationType = 'betaBuildLocalizations';
const requestTimeout = 15_000;
const buildWait = 8 * 60_000;
const pollInterval = 15_000;
const internalStates = new Set([
    'PROCESSING', 'PROCESSING_EXCEPTION', 'MISSING_EXPORT_COMPLIANCE',
    'READY_FOR_BETA_TESTING', 'IN_BETA_TESTING', 'EXPIRED', 'IN_EXPORT_COMPLIANCE_REVIEW',
]);

// Errors of this type contain only fixed diagnostics and HTTP status codes.
class NotesError extends Error {
    constructor(message, status) {
        super(status ? `${message} (HTTP ${status}).` : message);
        this.status = status;
    }
}

export function createToken({ keyBase64, keyId, issuerId }, now = Date.now()) {
    const privateKey = createPrivateKey(Buffer.from(keyBase64, 'base64'));
    if (privateKey.asymmetricKeyDetails?.namedCurve !== 'prime256v1') {
        throw new NotesError('Expected a P-256 App Store Connect API key.');
    }
    const issuedAt = Math.floor(now / 1000);
    const header = { alg: 'ES256', kid: keyId, typ: 'JWT' };
    const payload = { iss: issuerId, iat: issuedAt, exp: issuedAt + 600, aud: 'appstoreconnect-v1' };
    const unsigned = [header, payload].map(value => Buffer.from(JSON.stringify(value)).toString('base64url')).join('.');
    const signature = sign('sha256', Buffer.from(unsigned), { key: privateKey, dsaEncoding: 'ieee-p1363' });
    return `${unsigned}.${signature.toString('base64url')}`;
}

function appleClient(token, fetch) {
    return async function request(phase, path, { query, method = 'GET', data, timeout = requestTimeout } = {}) {
        const url = new URL(path, api);
        if (query) url.search = new URLSearchParams(query);
        let response;
        try {
            response = await fetch(url, {
                method,
                headers: {
                    Accept: 'application/json',
                    Authorization: `Bearer ${token}`,
                    ...(data ? { 'Content-Type': 'application/json' } : {}),
                },
                body: data ? JSON.stringify({ data }) : undefined,
                redirect: 'error',
                signal: AbortSignal.timeout(timeout),
            });
        } catch {
            throw new NotesError(`${phase} could not reach App Store Connect.`);
        }
        if (!response.ok) {
            await response.body?.cancel().catch(() => {});
            throw new NotesError(`${phase} was rejected by App Store Connect`, response.status);
        }
        try {
            return await response.json();
        } catch {
            throw new NotesError(`${phase} returned unreadable data from App Store Connect.`);
        }
    };
}

function resourceId(resource, type) {
    if (resource?.type !== type || typeof resource.id !== 'string' ||
        !/^[A-Za-z0-9][A-Za-z0-9._~-]*$/.test(resource.id)) {
        throw new NotesError('App Store Connect returned an unexpected resource.');
    }
    return resource.id;
}

function completeList(response) {
    if (!Array.isArray(response?.data) || response.links?.next) {
        throw new NotesError('App Store Connect returned an incomplete resource list.');
    }
    return response.data;
}

async function waitForBuild(request, appId, version, buildNumber, wait, now) {
    const deadline = now() + buildWait;
    const query = {
        'filter[app]': appId,
        'filter[version]': buildNumber,
        'filter[preReleaseVersion.version]': version,
        'filter[preReleaseVersion.platform]': 'IOS',
        include: 'preReleaseVersion',
        'fields[preReleaseVersions]': 'version,platform',
        'fields[builds]': 'version,processingState,preReleaseVersion,expired',
        limit: '2',
    };
    while (now() < deadline) {
        let response;
        try {
            response = await request('Build lookup', '/v1/builds', {
                query,
                timeout: Math.min(requestTimeout, Math.max(1, Math.ceil(deadline - now()))),
            });
        } catch (error) {
            if (error.status !== 429 && !(error.status >= 500 && error.status < 600)) throw error;
        }
        if (response) {
            const builds = completeList(response);
            if (builds.length > 1) throw new NotesError('App Store Connect returned multiple matching builds.');
            if (builds.length === 1) {
                const [build] = builds;
                const buildId = resourceId(build, 'builds');
                const trainId = resourceId(build.relationships?.preReleaseVersion?.data, 'preReleaseVersions');
                const train = response.included?.find(item => item.type === 'preReleaseVersions' && item.id === trainId);
                if (build.attributes?.version !== buildNumber ||
                    train?.attributes?.version !== version || train.attributes.platform !== 'IOS') {
                    throw new NotesError('App Store Connect returned a different build than requested.');
                }
                if (build.attributes.expired || ['FAILED', 'INVALID'].includes(build.attributes.processingState)) {
                    throw new NotesError('The uploaded App Store Connect build is expired, invalid, or failed processing.');
                }
                if (build.attributes.processingState === 'VALID') return buildId;
            }
        }
        const remaining = deadline - now();
        if (remaining > 0) await wait(Math.min(pollInterval, remaining));
    }
    throw new NotesError('The exact iOS build did not become valid in App Store Connect within eight minutes.');
}

async function listLocalizations(request, buildPath) {
    const response = await request('Localization lookup', `${buildPath}/betaBuildLocalizations`, {
        query: { limit: '200', 'fields[betaBuildLocalizations]': 'locale,whatsNew' },
    });
    const localizations = completeList(response).filter(item => item?.attributes?.locale === locale);
    if (localizations.length > 1) throw new NotesError('App Store Connect returned multiple en-US localizations.');
    return localizations[0];
}

async function upsertLocalization(request, buildPath, buildId, notes, log) {
    const existing = await listLocalizations(request, buildPath);
    if (existing?.attributes.whatsNew === notes) {
        resourceId(existing, localizationType);
        log('Verified existing en-US What to Test text.');
        return;
    }

    let id;
    if (existing) {
        id = resourceId(existing, localizationType);
        await request('Localization update', `/v1/${localizationType}/${id}`, {
            method: 'PATCH',
            data: { type: localizationType, id, attributes: { whatsNew: notes } },
        });
    } else {
        const created = await request('Localization creation', `/v1/${localizationType}`, {
            method: 'POST',
            data: {
                type: localizationType,
                attributes: { locale, whatsNew: notes },
                relationships: { build: { data: { type: 'builds', id: buildId } } },
            },
        });
        id = resourceId(created?.data, localizationType);
    }

    const saved = await listLocalizations(request, buildPath);
    if (saved?.id !== id || saved.attributes.whatsNew !== notes) {
        throw new NotesError('Could not verify the saved en-US What to Test text.');
    }
    resourceId(saved, localizationType);
    log('Verified saved en-US What to Test text.');
}

async function reportAvailability(request, buildPath, buildId, log) {
    const [detail, groups] = await Promise.allSettled([
        request('Build beta detail lookup', `${buildPath}/buildBetaDetail`, {
            query: { 'fields[buildBetaDetails]': 'internalBuildState' },
        }),
        request('Build beta group lookup', buildPath, {
            query: {
                'fields[builds]': 'betaGroups',
                include: 'betaGroups',
                'fields[betaGroups]': 'isInternalGroup',
                'limit[betaGroups]': '50',
            },
        }),
    ]);

    const state = detail.value?.data?.attributes?.internalBuildState;
    if (internalStates.has(state)) {
        log(`Internal TestFlight state: ${state}.`);
    } else {
        log(`::warning::Internal TestFlight state could not be verified${statusSuffix(detail)}.`);
    }
    const hasInternalGroup = internalGroupAssociation(groups.value, buildId);
    if (hasInternalGroup === true) {
        log('Internal TestFlight group association verified.');
    } else if (hasInternalGroup === false) {
        log('::warning::App Store Connect returned no explicit internal TestFlight group association for this build. Automatic distribution may still apply.');
    } else {
        log(`::warning::Internal TestFlight group association could not be verified${statusSuffix(groups)}.`);
    }
}

function internalGroupAssociation(response, buildId) {
    const build = response?.data;
    const relationship = build?.relationships?.betaGroups;
    const references = relationship?.data;
    if (build?.type !== 'builds' || build.id !== buildId || !Array.isArray(references)) {
        return undefined;
    }

    const included = Array.isArray(response.included) ? response.included : [];
    const flags = references.map(reference => {
        if (reference?.type !== 'betaGroups' || typeof reference.id !== 'string' || !reference.id) {
            return undefined;
        }
        const matches = included.filter(group => group?.type === 'betaGroups' && group.id === reference.id);
        return matches.length === 1 ? matches[0].attributes?.isInternalGroup : undefined;
    });
    if (flags.includes(true)) {
        return true;
    }
    if (!response.links?.next && !relationship.links?.next && references.length < 50 &&
        !(relationship.meta?.paging?.total > references.length) && flags.every(flag => flag === false)) {
        return false;
    }
    return undefined;
}

function statusSuffix(result) {
    return result.reason?.status ? ` (HTTP ${result.reason.status})` : '';
}

export async function publishNotes(
    { token, bundleId, version, buildNumber, notes },
    { fetch = globalThis.fetch, wait = sleep, now = () => performance.now(), log = console.log } = {},
) {
    const request = appleClient(token, fetch);
    log(`Looking for the uploaded iOS build ${version} (${buildNumber}) in App Store Connect.`);
    const apps = completeList(await request('App lookup', '/v1/apps', {
        query: { 'filter[bundleId]': bundleId, 'fields[apps]': 'bundleId', limit: '2' },
    }));
    if (apps.length !== 1 || apps[0].attributes?.bundleId !== bundleId) {
        throw new NotesError('Expected one App Store Connect app matching the configured bundle ID.');
    }
    const appId = resourceId(apps[0], 'apps');
    const buildId = await waitForBuild(request, appId, version, buildNumber, wait, now);
    const buildPath = `/v1/builds/${buildId}`;

    log('The exact iOS build is valid. Checking its en-US TestFlight notes.');
    try {
        await upsertLocalization(request, buildPath, buildId, notes, log);
    } catch (error) {
        if (error.status === 403) {
            log('::warning::The App Store Connect API key was denied access to TestFlight localization metadata. The upload succeeded. Check the key’s permissions before retrying this job.');
        }
        throw error;
    } finally {
        await reportAvailability(request, buildPath, buildId, log);
    }
}

async function main() {
    const env = process.env;
    const version = env.TESTFLIGHT_MARKETING_VERSION;
    const buildNumber = env.TESTFLIGHT_BUILD_NUMBER;
    const bundleId = env.TESTFLIGHT_BUNDLE_ID;
    if (!bundleId || !/^\d+(\.\d+){0,2}$/.test(version ?? '') || !/^\d+$/.test(buildNumber ?? '')) {
        throw new NotesError('Verified archive metadata is missing or invalid.');
    }
    let notes;
    try {
        notes = (await readFile(`release-notes/${version}.md`, 'utf8')).trim();
    } catch {
        throw new NotesError('Could not read the matching versioned release notes file.');
    }
    if (!notes) throw new NotesError('The matching versioned release notes file is empty.');

    const keyBase64 = env.APP_STORE_CONNECT_KEY_BASE64;
    const keyId = env.APP_STORE_CONNECT_KEY_ID;
    const issuerId = env.APP_STORE_CONNECT_ISSUER_ID;
    if (!keyBase64 || !keyId || !issuerId) throw new NotesError('App Store Connect API credentials are missing.');
    let token;
    try {
        token = createToken({ keyBase64, keyId, issuerId });
    } catch {
        throw new NotesError('Could not sign an App Store Connect token with the configured P-256 key.');
    }
    await publishNotes({ token, bundleId, version, buildNumber, notes });
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
    main().catch(error => {
        const message = error instanceof NotesError ? error.message : 'Unexpected TestFlight notes publication failure.';
        console.error(`::error::${message}`);
        process.exitCode = 1;
    });
}
