// Code-signature check of the socket peer (#341). Header-only interface: socket_server.mm only calls Accept, the
// socket tests pass a fake; the real verifier (Security framework) is peer_verify.mm, linked into the host and
// tests/peer_verify_tests.mm only.
// Real impl: the peer's audit token (getsockopt LOCAL_PEERTOKEN, never the racy pid) -> SecCodeCopyGuestWithAttributes
// (kSecGuestAttributeAudit) -> SecCodeCheckValidity against TeamRequirement(<our own Team ID>). Any error = reject.
// Defence in depth, NOT proof of the daemon (#483): LOCAL_PEERTOKEN describes whichever process last used the other end,
// so a same-uid process can connect, keep the socket in a forked child and exec a suspended signed percolatord in its
// own place (POSIX_SPAWN_SETEXEC|POSIX_SPAWN_START_SUSPENDED) and pass. The per-launch token (--token-fd) is the gate;
// the daemon sends it only after checking this listener is the host it spawned (pid + start time).
#pragma once

#include <memory>
#include <string>
#include <string_view>

namespace pbh {

class PeerVerifier {
 public:
  virtual ~PeerVerifier() = default;
  // Server queue, after the same-uid check, before any line is read. false = close the connection (counted failure).
  virtual bool Accept(int socket_fd) = 0;
};

// nullptr when the host itself has no Team ID (adhoc/dev signing): the signature step is skipped (logged once
// "peer signature check skipped (host has no Team ID)"); token + uid remain. When our own signature cannot be read
// or the requirement cannot be built, a verifier that rejects every peer (fail closed).
std::unique_ptr<PeerVerifier> MakeCodeSignatureVerifier();

// Test seam (tests/peer_verify_tests.mm): the same real verifier (audit token -> guest code -> validity) against an
// arbitrary requirement string; one that cannot be built gives the reject-all verifier. Never used by the host.
std::unique_ptr<PeerVerifier> MakeRequirementVerifierForTesting(const std::string& requirement);

// Apple Team ID: exactly 10 of [A-Z0-9] (validated before it is interpolated into a requirement string).
inline bool IsValidTeamId(std::string_view team) {
  if (team.size() != 10) return false;
  for (char c : team) {
    if (!((c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9'))) return false;
  }
  return true;
}

// The requirement every peer must satisfy; empty for an invalid Team ID.
inline std::string TeamRequirement(std::string_view team) {
  if (!IsValidTeamId(team)) return "";
  return "anchor apple generic and certificate leaf[subject.OU] = \"" + std::string(team) + "\"";
}

}  // namespace pbh
