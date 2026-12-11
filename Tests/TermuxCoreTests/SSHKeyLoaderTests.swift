import XCTest
@testable import TermuxCore

/// Tests for reading OpenSSH private keys.
///
/// The keys below were generated on the development host with `ssh-keygen` and
/// are committed only so the parser is exercised against real files: they are
/// not used to reach anything.
final class SSHKeyLoaderTests: XCTestCase {

    /// Joins the lines of a key file, which is stored line by line above so the
    /// test file stays readable.
    static func key(_ lines: [String]) -> String {
        lines.joined(separator: "\n") + "\n"
    }

    static let ed25519 = key([
        "-----BEGIN OPENSSH PRIVATE KEY-----",
        "b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW",
        "QyNTUxOQAAACDgxOjmaq9NWqhqn6iDaMVup3j1NX5bIfZgS95skClPVQAAAJCfKUvrnylL",
        "6wAAAAtzc2gtZWQyNTUxOQAAACDgxOjmaq9NWqhqn6iDaMVup3j1NX5bIfZgS95skClPVQ",
        "AAAEDKMsS3WZ7LXvOeKpULtvHc7menWtZaq8Y936KyWa0/y+DE6OZqr01aqGqfqINoxW6n",
        "ePU1flsh9mBL3myQKU9VAAAACnRvaXNoLXRlc3QBAgM=",
        "-----END OPENSSH PRIVATE KEY-----",
    ])

    static let ed25519Public = key([
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIODE6OZqr01aqGqfqINoxW6nePU1flsh9mBL3myQKU9V toish-test",
    ])

    static let ecdsa = key([
        "-----BEGIN OPENSSH PRIVATE KEY-----",
        "b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAaAAAABNlY2RzYS",
        "1zaGEyLW5pc3RwMjU2AAAACG5pc3RwMjU2AAAAQQTl6YnqkgsoTW0RfIBH5W4zbtNwFHG1",
        "EKct+UF2CBSUwSCNB+YeDhnP2RiYcG/t5TyzZ9XNxLWQ0qf3TLMKlUUrAAAAqBccfrwXHH",
        "68AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBOXpieqSCyhNbRF8",
        "gEflbjNu03AUcbUQpy35QXYIFJTBII0H5h4OGc/ZGJhwb+3lPLNn1c3EtZDSp/dMswqVRS",
        "sAAAAhAK/0pWqoDqMq12/s6+0A1guLk0vvmTc25DiTrqCVEPdOAAAAC3RvaXNoLWVjZHNh",
        "AQIDBA==",
        "-----END OPENSSH PRIVATE KEY-----",
    ])

    static let ecdsaPublic = key([
        "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBOXpieqSCyhNbRF8gEflbjNu03AUcbUQpy35QXYIFJTBII0H5h4OGc/ZGJhwb+3lPLNn1c3EtZDSp/dMswqVRSs= toish-ecdsa",
    ])

    static let encrypted = key([
        "-----BEGIN OPENSSH PRIVATE KEY-----",
        "b3BlbnNzaC1rZXktdjEAAAAACmFlczI1Ni1jdHIAAAAGYmNyeXB0AAAAGAAAABCUteFHiZ",
        "qY7ZBxacMXmKmqAAAAGAAAAAEAAAAzAAAAC3NzaC1lZDI1NTE5AAAAIInqKHHsktYJ6v8C",
        "gujpiBO14kVL4hykTuBHnKjRN1ziAAAAkJSpVxwGALAouzDpsVD+k2EPyRkXpvegXyfpEO",
        "PHGjIXctzDFa5phhQuVCYNz0ohewlh+TuX33fd8lN5fjLiWp1kCThPIHGy6odnDUbfkZWz",
        "R1qum//23WJNlZsvIvC1ZG6Lx6eTUNMGUkpc4S1Dt5Bl/y5faAFWOo7MzSH0oewsV8K4EW",
        "8OnS5dDzbc++FL+Q==",
        "-----END OPENSSH PRIVATE KEY-----",
    ])

    static let rsa = key([
        "-----BEGIN OPENSSH PRIVATE KEY-----",
        "b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAABFwAAAAdzc2gtcn",
        "NhAAAAAwEAAQAAAQEAskgIlf6EQJnZGWszJ7h1AebxrXwJELVL4E9/r5liHQcXJt7TTKfH",
        "zz/7giw0l5rahVEvFLQ+KKoLUaCcswIegXqHYx4eph6ex4enBt1IEun0+amhfyi6gNCqdg",
        "6to7Y5WxCd4qMLHBM67K6QrA0tzHLqesceRVB7mjLk7LIpaEE6TzVqjaYBINYAUiz835u2",
        "c6u+k8qfgag8zVhOhrMcZ0TWQ8o9KKlJgZ+83bE//p3XIctvCrOILi5js7EmV0xdJ1mRd7",
        "elTkueBF46cjjVfPZxVZUy4JNS/aArI7/SWGjs4PSNicbN7x3Ivh1jN1HzevxJf9tSfcCN",
        "bN5UFS5CUwAAA7iq6QqequkKngAAAAdzc2gtcnNhAAABAQCySAiV/oRAmdkZazMnuHUB5v",
        "GtfAkQtUvgT3+vmWIdBxcm3tNMp8fPP/uCLDSXmtqFUS8UtD4oqgtRoJyzAh6BeodjHh6m",
        "Hp7Hh6cG3UgS6fT5qaF/KLqA0Kp2Dq2jtjlbEJ3iowscEzrsrpCsDS3Mcup6xx5FUHuaMu",
        "TssiloQTpPNWqNpgEg1gBSLPzfm7Zzq76Typ+BqDzNWE6GsxxnRNZDyj0oqUmBn7zdsT/+",
        "ndchy28Ks4guLmOzsSZXTF0nWZF3t6VOS54EXjpyONV89nFVlTLgk1L9oCsjv9JYaOzg9I",
        "2Jxs3vHci+HWM3UfN6/El/21J9wI1s3lQVLkJTAAAAAwEAAQAAAQACvqsrLAT7PaMjCgx6",
        "kxNyGQ0lf6BgGnp1lKPBn1nsWnyXw5x7NKYV4cVMhsO0hdTRcqOH7RJ768pK0m83LlQr6C",
        "gHdaJBKn2FUuhWabe/WszDv0HWRFlCvHOzZ5xyxc5yQXo80AfOwdkJZdKiY32OBULo6wHj",
        "TU7p29i8cC3FBh16ZeIkaiwxK6gq3A3mwJiFi9GI+J6ThN4hmV1wied/LMzHksrOwtEeca",
        "TPBQPSPSjj5YJav9zDbQ9pZ0AznsmPwo3HJogALcDaNb7uebcqpay0iElmo29GApi78+7e",
        "UB1KADAUPQ3UBkPv9bT6QCWJqzOWHw2XscMAK2zQJA3hAAAAgAeLY4AD5dVSw+tK/HLoHV",
        "hNH227GJB/rqTTghsriKTJL2iy1eWX7ce94uZ0Q3yo42d/QUb0W3XEAwCXCRuqbWtaUIZ4",
        "wnkUW6MUsuqW99Rk7rNmlqW+PzTp2kCyRnd344pEcIOsFzK+2Hx+7XZN4QVuDU8hRVCI4/",
        "gRqspCghxgAAAAgQDg/xChuzU7UTQq41ipJq+2ocAjufd09+hdL9qUHwKsLJArO3ejICkF",
        "CWEexXoWTboTWvnWFnWx3BTxEwVkkxtI57c0G8ve3dApDa1MK7Lc8aZOJt+IMgs0HQHIjE",
        "nJmVNKS98/FSuhx7pxyTuwCTVaplsGcw/LBsYwxc/3HGXsgwAAAIEAytkPFNyCYP+fdutZ",
        "FNmGcXLxrGkisbvfbE84dCZllUB3R7wQCAF+A7SweOI39uIdlFE/I6vgl9VQzJRTDmvmsa",
        "rtVAvr/ZHIEkb3rolXH8c6/VOAJkK+cDUjprO1QUNGcxuvi78qQG5nqZxswKNMGH8xj9gd",
        "C3YgfyzpEjxOCfEAAAABcgEC",
        "-----END OPENSSH PRIVATE KEY-----",
    ])

    // MARK: - Supported keys

    /// The comment at the end of an OpenSSH public key line is not part of the
    /// key, and the derived one has none, so only the algorithm and the
    /// base64 blob are compared.
    private func keyPart(_ line: String) -> String {
        line.split(separator: " ").prefix(2).joined(separator: " ")
    }

    func testLoadsEd25519KeyAndDerivesItsPublicHalf() throws {
        let key = try SSHKeyLoader.load(Self.ed25519)
        XCTAssertEqual(
            keyPart(SSHKeyLoader.openSSHPublicKey(for: key)),
            keyPart(Self.ed25519Public)
        )
    }

    func testLoadsECDSAP256Key() throws {
        let key = try SSHKeyLoader.load(Self.ecdsa)
        XCTAssertEqual(
            keyPart(SSHKeyLoader.openSSHPublicKey(for: key)),
            keyPart(Self.ecdsaPublic)
        )
    }

    // MARK: - Refused keys

    func testEncryptedKeyIsRefusedWithAnActionableMessage() {
        XCTAssertThrowsError(try SSHKeyLoader.load(Self.encrypted)) { error in
            guard case SSHKeyLoader.KeyError.encrypted = error else {
                return XCTFail("expected .encrypted, got \(error)")
            }
            XCTAssertTrue("\(error)".contains("passphrase"))
        }
    }

    func testRSAKeyIsRefusedAsUnsupported() {
        XCTAssertThrowsError(try SSHKeyLoader.load(Self.rsa)) { error in
            guard case SSHKeyLoader.KeyError.unsupportedAlgorithm(let name) = error else {
                return XCTFail("expected .unsupportedAlgorithm, got \(error)")
            }
            XCTAssertTrue(name.contains("rsa"), name)
        }
    }

    func testPEMKeyIsRefused() {
        let pem = "-----BEGIN RSA PRIVATE KEY-----\nMIIEow==\n-----END RSA PRIVATE KEY-----\n"
        XCTAssertThrowsError(try SSHKeyLoader.load(pem)) { error in
            guard case SSHKeyLoader.KeyError.notPEM = error else {
                return XCTFail("expected .notPEM, got \(error)")
            }
        }
    }

    func testGarbageIsRefused() {
        let garbage = "-----BEGIN OPENSSH PRIVATE KEY-----\nZ2FyYmFnZQ==\n-----END OPENSSH PRIVATE KEY-----\n"
        XCTAssertThrowsError(try SSHKeyLoader.load(garbage))
    }
}
