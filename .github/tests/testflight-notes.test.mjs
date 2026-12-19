import assert from 'node:assert/strict';
import { generateKeyPairSync, verify } from 'node:crypto';
import { test } from 'node:test';
import { createToken, publishNotes } from '../scripts/testflight-notes.mjs';

const input = {
    token: 'fake-token',
    bundleId: 'io.github.jasontfox.floodlight',
    version: '1.2.3',
    buildNumber: '1234',
    notes: '- Shipped a feature.\n- Fixed a bug.',
};
const app = { type: 'apps', id: '123', attributes: { bundleId: input.bundleId } };
const build = {
    type: 'builds', id: 'build-id', attributes: { version: input.buildNumber, processingState: 'VALID' },
    relationships: { preReleaseVersion: { data: { type: 'preReleaseVersions', id: 'train-id' } } },
};
const train = {
    type: 'preReleaseVersions', id: 'train-id', attributes: { version: input.version, platform: 'IOS' },
};
function localization(whatsNew = input.notes, locale = 'en-US') {
    return { type: 'betaBuildLocalizations', id: 'localization-id', attributes: { locale, whatsNew } };
}

const internalGroup = { type: 'betaGroups', id: 'internal', attributes: { isInternalGroup: true } };

function mockApple({
    builds = [{ data: [build], included: [train] }],
    localizations = [],
    writeStatus = 200,
    savedNotes = input.notes,
    state = 'IN_BETA_TESTING',
    groups = [internalGroup],
    includedGroups = groups,
    groupBuild = build,
    groupLinks,
    groupTotal,
} = {}) {
    let current = localizations;
    let lookedUp = 0;
    const writes = [];
    const logs = [];
    const delays = [];
    let time = 0;

    const options = {
        log: message => logs.push(message),
        now: () => time,
        wait: async delay => {
            delays.push(delay);
            time += delay;
        },
        fetch: async (url, options) => {
            assert.equal(url.origin, 'https://api.appstoreconnect.apple.com');
            assert.equal(options.redirect, 'error');
            assert.equal(options.headers.Authorization, 'Bearer fake-token');
            const query = Object.fromEntries(url.searchParams);
            if (options.method !== 'GET') {
                const body = JSON.parse(options.body);
                writes.push({ path: url.pathname, method: options.method, body });
                if (writeStatus >= 400) {
                    return Response.json({ errors: [{ detail: 'private response contents' }] }, { status: writeStatus });
                }
                current = [localization(savedNotes)];
                return Response.json({ data: current[0] });
            }
            switch (url.pathname) {
                case '/v1/apps':
                    assert.equal(query['filter[bundleId]'], input.bundleId);
                    return Response.json({ data: [app] });
                case '/v1/builds':
                    assert.equal(query['filter[app]'], app.id);
                    assert.equal(query['filter[version]'], input.buildNumber);
                    assert.equal(query['filter[preReleaseVersion.version]'], input.version);
                    assert.equal(query['filter[preReleaseVersion.platform]'], 'IOS');
                    assert.equal(query.include, 'preReleaseVersion');
                    return Response.json(builds[Math.min(lookedUp++, builds.length - 1)]);
                case '/v1/builds/build-id/betaBuildLocalizations':
                    return Response.json({ data: current });
                case '/v1/builds/build-id/buildBetaDetail':
                    return Response.json({ data: { attributes: { internalBuildState: state } } });
                case '/v1/builds/build-id':
                    assert.deepEqual(query, {
                        'fields[builds]': 'betaGroups',
                        include: 'betaGroups',
                        'fields[betaGroups]': 'isInternalGroup',
                        'limit[betaGroups]': '50',
                    });
                    return Response.json({
                        data: {
                            ...groupBuild,
                            relationships: {
                                betaGroups: {
                                    data: groups.map(({ id, type }) => ({ id, type })),
                                    links: groupLinks,
                                    meta: { paging: { total: groupTotal } },
                                },
                            },
                        },
                        included: includedGroups,
                    });
                default:
                    assert.fail(`Unexpected path: ${url.pathname}`);
            }
        },
    };
    return { options, writes, logs, delays };
}

test('signs a ten-minute App Store Connect token with a P1363 ECDSA signature', () => {
    const { publicKey, privateKey } = generateKeyPairSync('ec', { namedCurve: 'P-256' });
    const keyBase64 = Buffer.from(privateKey.export({ type: 'pkcs8', format: 'pem' })).toString('base64');
    const [header, payload, signature] = createToken({ keyBase64, keyId: 'FAKEKEY', issuerId: 'fake-issuer' }, 1_234_000).split('.');
    const decode = value => JSON.parse(Buffer.from(value, 'base64url'));
    assert.deepEqual(decode(header), { alg: 'ES256', kid: 'FAKEKEY', typ: 'JWT' });
    assert.deepEqual(decode(payload), { iss: 'fake-issuer', iat: 1234, exp: 1834, aud: 'appstoreconnect-v1' });
    const signatureBytes = Buffer.from(signature, 'base64url');
    assert.equal(signatureBytes.length, 64);
    assert.ok(verify('sha256', Buffer.from(`${header}.${payload}`), {
        key: publicKey, dsaEncoding: 'ieee-p1363',
    }, signatureBytes));
});

test('waits for the exact iOS build and creates its en-US localization', async () => {
    const processing = { ...build, attributes: { ...build.attributes, processingState: 'PROCESSING' } };
    const apple = mockApple({
        builds: [{ data: [] }, { data: [processing], included: [train] }, { data: [build], included: [train] }],
        localizations: [localization('Existing translation', 'fr-FR')],
    });
    await publishNotes(input, apple.options);
    assert.deepEqual(apple.delays, [15_000, 15_000]);
    assert.deepEqual(apple.writes, [{
        method: 'POST',
        path: '/v1/betaBuildLocalizations',
        body: {
            data: {
                type: 'betaBuildLocalizations',
                attributes: { locale: 'en-US', whatsNew: input.notes },
                relationships: { build: { data: { type: 'builds', id: build.id } } },
            },
        },
    }]);
    assert.ok(apple.logs.includes('Verified saved en-US What to Test text.'));
    assert.ok(apple.logs.includes('Internal TestFlight state: IN_BETA_TESTING.'));
    assert.ok(apple.logs.includes('Internal TestFlight group association verified.'));
});

test('updates only the existing en-US localization and reports pending internal distribution', async () => {
    const apple = mockApple({
        localizations: [localization('Old notes')],
        state: 'MISSING_EXPORT_COMPLIANCE',
        groups: [],
    });
    await publishNotes(input, apple.options);
    assert.deepEqual(apple.writes, [{
        method: 'PATCH',
        path: '/v1/betaBuildLocalizations/localization-id',
        body: { data: { type: 'betaBuildLocalizations', id: 'localization-id', attributes: { whatsNew: input.notes } } },
    }]);
    assert.ok(apple.logs.includes('Internal TestFlight state: MISSING_EXPORT_COMPLIANCE.'));
    assert.ok(apple.logs.some(message => message.includes('no explicit internal TestFlight group association')));
});

test('ignores internal groups outside the exact build relationship', async () => {
    const externalGroup = { type: 'betaGroups', id: 'external', attributes: { isInternalGroup: false } };
    const apple = mockApple({ groups: [externalGroup], includedGroups: [externalGroup, internalGroup] });
    await publishNotes(input, apple.options);
    assert.ok(apple.logs.some(message => message.includes('no explicit internal TestFlight group association')));
    assert.ok(!apple.logs.includes('Internal TestFlight group association verified.'));
});

test('warns when absence of an internal group cannot be established', async () => {
    const externalGroup = { type: 'betaGroups', id: 'external', attributes: { isInternalGroup: false } };
    for (const options of [
        { includedGroups: [{ ...internalGroup, type: 'builds' }] },
        { groupBuild: { ...build, id: 'other-build' } },
        { groupBuild: { ...build, type: 'apps' } },
        { groups: [externalGroup], groupLinks: { next: '/next-page' } },
        { groups: [externalGroup], groupTotal: 2 },
    ]) {
        const apple = mockApple(options);
        await publishNotes(input, apple.options);
        assert.ok(apple.logs.includes('Internal TestFlight state: IN_BETA_TESTING.'));
        assert.ok(apple.logs.includes('::warning::Internal TestFlight group association could not be verified.'));
    }
});

test('leaves matching notes unchanged on a metadata retry', async () => {
    const apple = mockApple({ localizations: [localization()] });
    await publishNotes(input, apple.options);
    assert.deepEqual(apple.writes, []);
    assert.ok(apple.logs.includes('Verified existing en-US What to Test text.'));
});

test('rejects a different platform even when Apple returns the same version and build number', async () => {
    const wrongTrain = { ...train, attributes: { ...train.attributes, platform: 'MAC_OS' } };
    const apple = mockApple({ builds: [{ data: [build], included: [wrongTrain] }] });
    await assert.rejects(publishNotes(input, apple.options), /different build than requested/);
    assert.deepEqual(apple.writes, []);
});

test('stops polling after eight minutes without writing notes', async () => {
    const apple = mockApple({ builds: [{ data: [] }] });
    await assert.rejects(publishNotes(input, apple.options), /within eight minutes/);
    assert.deepEqual(apple.delays, Array(32).fill(15_000));
    assert.deepEqual(apple.writes, []);
});

test('reports localization write permission failures without exposing the response', async () => {
    const apple = mockApple({ writeStatus: 403 });
    await assert.rejects(publishNotes(input, apple.options), {
        message: 'Localization creation was rejected by App Store Connect (HTTP 403).',
    });
    assert.equal(apple.writes.length, 1);
    assert.ok(apple.logs.some(message => message.includes('denied access')));
    assert.ok(apple.logs.includes('Internal TestFlight group association verified.'));
    assert.ok(apple.logs.every(message => !message.includes('private response contents')));
});

test('fails when Apple does not return the saved text', async () => {
    const apple = mockApple({ savedNotes: 'Wrong notes' });
    await assert.rejects(publishNotes(input, apple.options), /Could not verify the saved/);
});
