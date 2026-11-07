#include "peer_verify.h"

#import <Foundation/Foundation.h>
#import <Security/Security.h>

#include <sys/socket.h>
#include <sys/un.h>

#include "log.h"

namespace pbh {

namespace {

// Rejects every peer: our own signature or the requirement could not be read/built (fail closed).
class RejectAll final : public PeerVerifier {
 public:
  bool Accept(int) override { return false; }
};

class CodeSignatureVerifier final : public PeerVerifier {
 public:
  explicit CodeSignatureVerifier(SecRequirementRef requirement) : requirement_(requirement) {}
  ~CodeSignatureVerifier() override { CFRelease(requirement_); }
  CodeSignatureVerifier(const CodeSignatureVerifier&) = delete;
  CodeSignatureVerifier& operator=(const CodeSignatureVerifier&) = delete;

  bool Accept(int fd) override {
    @autoreleasepool {
    audit_token_t token{};
    socklen_t len = sizeof token;
    if (getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &len) != 0 || len != sizeof token) {
      Log("peer signature: no audit token, rejected");
      return false;
    }
    NSData* data = [NSData dataWithBytes:&token length:sizeof token];
    NSDictionary* attrs = @{(__bridge NSString*)kSecGuestAttributeAudit : data};
    SecCodeRef code = nullptr;
    OSStatus status = SecCodeCopyGuestWithAttributes(nullptr, (__bridge CFDictionaryRef)attrs, kSecCSDefaultFlags, &code);
    if (status != errSecSuccess || !code) {
      Log("peer signature: no code for the peer (%d), rejected", static_cast<int>(status));
      return false;
    }
    status = SecCodeCheckValidity(code, kSecCSDefaultFlags, requirement_);
    CFRelease(code);
    if (status != errSecSuccess) {
      Log("peer signature: requirement not met (%d), rejected", static_cast<int>(status));
      return false;
    }
    return true;
    }
  }

 private:
  SecRequirementRef requirement_;
};

}  // namespace

std::unique_ptr<PeerVerifier> MakeCodeSignatureVerifier() {
  SecCodeRef self = nullptr;
  if (SecCodeCopySelf(kSecCSDefaultFlags, &self) != errSecSuccess || !self) {
    Log("peer signature: cannot read our own code, every peer rejected");
    return std::make_unique<RejectAll>();
  }
  SecStaticCodeRef static_self = nullptr;
  OSStatus status = SecCodeCopyStaticCode(self, kSecCSDefaultFlags, &static_self);
  CFRelease(self);
  if (status != errSecSuccess || !static_self) {
    Log("peer signature: cannot read our own static code (%d), every peer rejected", static_cast<int>(status));
    return std::make_unique<RejectAll>();
  }
  CFDictionaryRef info = nullptr;
  status = SecCodeCopySigningInformation(static_self, kSecCSSigningInformation, &info);
  CFRelease(static_self);
  if (status != errSecSuccess || !info) {
    Log("peer signature: cannot read our signing information (%d), every peer rejected", static_cast<int>(status));
    return std::make_unique<RejectAll>();
  }
  NSDictionary* dict = CFBridgingRelease(info);
  id team = dict[(__bridge NSString*)kSecCodeInfoTeamIdentifier];
  if (!team) {
    Log("peer signature check skipped (host has no Team ID)");
    return nullptr;
  }
  std::string text;
  if ([team isKindOfClass:NSString.class]) {
    const char* utf8 = [(NSString*)team UTF8String];
    text = utf8 ? utf8 : "";
  }
  std::string requirement = TeamRequirement(text);
  if (requirement.empty()) {
    Log("peer signature: our Team ID is not 10 of [A-Z0-9], every peer rejected");
    return std::make_unique<RejectAll>();
  }
  SecRequirementRef req = nullptr;
  status = SecRequirementCreateWithString((__bridge CFStringRef)@(requirement.c_str()), kSecCSDefaultFlags, &req);
  if (status != errSecSuccess || !req) {
    Log("peer signature: cannot build the requirement (%d), every peer rejected", static_cast<int>(status));
    return std::make_unique<RejectAll>();
  }
  Log("peer signature: requiring Team ID %s", text.c_str());
  return std::make_unique<CodeSignatureVerifier>(req);
}

std::unique_ptr<PeerVerifier> MakeRequirementVerifierForTesting(const std::string& requirement) {
  SecRequirementRef req = nullptr;
  NSString* text = @(requirement.c_str());
  if (!text || SecRequirementCreateWithString((__bridge CFStringRef)text, kSecCSDefaultFlags, &req) != errSecSuccess ||
      !req) {
    return std::make_unique<RejectAll>();
  }
  return std::make_unique<CodeSignatureVerifier>(req);
}

}  // namespace pbh
