import Foundation
import Security

enum DelugeBuiltInCertificate {
    private static let rsaSHA256: [UInt8] = [
        0x06, 0x09, 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x0b, 0x05, 0x00
    ]

    static func matches(_ certificate: SecCertificate) -> Bool {
        var commonName: CFString?
        guard SecCertificateCopyCommonName(certificate, &commonName) == errSecSuccess,
              commonName as String? == "Deluge Daemon",
              let key = SecCertificateCopyKey(certificate),
              SecKeyIsAlgorithmSupported(key, .verify, .rsaSignatureMessagePKCS1v15SHA256),
              SecKeyGetBlockSize(key) >= 256
        else { return false }

        let der = Array(SecCertificateCopyData(certificate) as Data)
        var certificateFields = der[...]
        guard var fields = read(0x30, from: &certificateFields), certificateFields.isEmpty else { return false }

        let signedStart = fields.startIndex
        guard var signed = read(0x30, from: &fields) else { return false }
        let signedEnd = fields.startIndex
        guard read(0x30, from: &fields)?.elementsEqual(rsaSHA256) == true,
              let signature = read(0x03, from: &fields), signature.first == 0, fields.isEmpty
        else { return false }

        // A v1 TBSCertificate has exactly these fields, with no version or extensions.
        guard read(0x02, from: &signed) != nil,
              read(0x30, from: &signed)?.elementsEqual(rsaSHA256) == true,
              read(0x30, from: &signed) != nil, // Issuer
              read(0x30, from: &signed) != nil, // Validity
              read(0x30, from: &signed) != nil, // Subject
              read(0x30, from: &signed) != nil, // Subject public key information
              signed.isEmpty
        else { return false }

        return SecKeyVerifySignature(
            key, .rsaSignatureMessagePKCS1v15SHA256, Data(der[signedStart..<signedEnd]) as CFData,
            Data(signature.dropFirst()) as CFData, nil
        )
    }

    private static func read(_ tag: UInt8, from bytes: inout ArraySlice<UInt8>) -> ArraySlice<UInt8>? {
        guard bytes.popFirst() == tag, let firstLength = bytes.popFirst() else { return nil }
        var length = Int(firstLength)
        if firstLength >= 0x80 {
            let lengthByteCount = Int(firstLength & 0x7f)
            guard (1...4).contains(lengthByteCount), bytes.count >= lengthByteCount,
                  bytes.first != 0
            else { return nil }
            length = bytes.prefix(lengthByteCount).reduce(0) { ($0 << 8) | Int($1) }
            guard length >= 0x80 else { return nil }
            bytes = bytes.dropFirst(lengthByteCount)
        }
        guard bytes.count >= length else { return nil }
        let value = bytes.prefix(length)
        bytes = bytes.dropFirst(length)
        return value
    }
}
