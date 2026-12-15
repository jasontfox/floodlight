import CryptoKit
import Foundation
import os
import Security

final class DelugeSessionDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    private let endpoint: DelugeEndpoint
    private let approvedFingerprint: String?
    private let failure = OSAllocatedUnfairLock<DelugeError?>(initialState: nil)

    init(endpoint: DelugeEndpoint, approvedFingerprint: String?) {
        self.endpoint = endpoint
        self.approvedFingerprint = approvedFingerprint?.uppercased()
    }

    var certificateFailure: DelugeError? {
        failure.withLock { $0 }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }

        guard endpoint.isHTTPS, space.host.lowercased() == endpoint.host, space.port == endpoint.port,
              let trust = space.serverTrust
        else {
            reject(.certificateRejected, completionHandler)
            return
        }

        var trustError: CFError?
        let systemTrusted = SecTrustEvaluateWithError(trust, &trustError)
        if systemTrusted && approvedFingerprint == nil {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first else {
            reject(.certificateRejected, completionHandler)
            return
        }

        let fingerprint = SHA256.hash(data: SecCertificateCopyData(leaf) as Data)
            .map { String(format: "%02X", $0) }.joined()
        if systemTrusted {
            guard fingerprint == approvedFingerprint else {
                reject(.certificateRejected, completionHandler)
                return
            }
            completionHandler(.performDefaultHandling, nil)
            return
        }

        guard chain.count == 1, let anchoredTrust = Self.approvedLeafTrust(leaf, systemError: trustError) else {
            reject(.certificateRejected, completionHandler)
            return
        }
        guard fingerprint == approvedFingerprint else {
            reject(.certificateApproval(fingerprint: fingerprint), completionHandler)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: anchoredTrust))
    }

    private static func approvedLeafTrust(_ leaf: SecCertificate, systemError: CFError?) -> SecTrust? {
        let now = Date()
        guard let systemError,
              CFErrorGetCode(systemError) == Int(errSecNotTrusted),
              let subject = SecCertificateCopyNormalizedSubjectSequence(leaf),
              let issuer = SecCertificateCopyNormalizedIssuerSequence(leaf), subject == issuer,
              let notBefore = SecCertificateCopyNotValidBeforeDate(leaf), (notBefore as Date) <= now,
              let notAfter = SecCertificateCopyNotValidAfterDate(leaf), now <= (notAfter as Date)
        else { return nil }

        // The approved fingerprint identifies the leaf at the endpoint in place of its DNS name.
        if let trust = anchoredTrust(for: leaf, policy: SecPolicyCreateSSL(true, nil)) {
            return trust
        }

        // Deluge 2.2.0 generates an extensionless v1 leaf, which Apple SSL policy rejects for missing server EKU.
        guard DelugeBuiltInCertificate.matches(leaf) else { return nil }
        return anchoredTrust(for: leaf, policy: SecPolicyCreateBasicX509())
    }

    private static func anchoredTrust(for leaf: SecCertificate, policy: SecPolicy) -> SecTrust? {
        var trust: SecTrust?
        guard SecTrustCreateWithCertificates(leaf, policy, &trust) == errSecSuccess,
              let trust,
              SecTrustSetAnchorCertificates(trust, [leaf] as CFArray) == errSecSuccess,
              SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess,
              SecTrustEvaluateWithError(trust, nil)
        else { return nil }
        return trust
    }

    private func reject(
        _ error: DelugeError,
        _ completionHandler: @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        failure.withLock { failure in
            if failure == nil { failure = error }
        }
        completionHandler(.cancelAuthenticationChallenge, nil)
    }
}
