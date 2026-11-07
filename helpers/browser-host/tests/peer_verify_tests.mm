// Tests for the real code-signature PeerVerifier (peer_verify.mm, Security framework) through
// MakeRequirementVerifierForTesting: a real AF_UNIX connection to ourselves (LOCAL_PEERTOKEN audit token ->
// SecCodeCopyGuestWithAttributes -> SecCodeCheckValidity). The test binary carries the linker's ad-hoc signature
// (identifier = output file name, no Team ID): `anchor apple` must reject it, `identifier "<name>"` must accept it.
// Errors reject: a non-socket fd, a closed fd, an unbuildable requirement.
#import <Foundation/Foundation.h>

#include <stdlib.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

#include <cstring>
#include <string>

#include "../src/peer_verify.h"
#include "test_main.h"

namespace {

struct Pair {
  int listener = -1;
  int client = -1;
  int server = -1;
  ~Pair() {
    for (int fd : {listener, client, server}) {
      if (fd >= 0) close(fd);
    }
  }
};

// Listening socket in a private temp dir, a client connected to it, the accepted server end (the one verified).
bool Connect(Pair& p, const std::string& dir) {
  std::string path = dir + "/s";
  sockaddr_un addr{};
  addr.sun_family = AF_UNIX;
  if (path.size() >= sizeof addr.sun_path) return false;
  std::memcpy(addr.sun_path, path.c_str(), path.size() + 1);
  unlink(path.c_str());
  p.listener = socket(AF_UNIX, SOCK_STREAM, 0);
  if (p.listener < 0 || bind(p.listener, reinterpret_cast<sockaddr*>(&addr), sizeof addr) != 0 ||
      listen(p.listener, 1) != 0) {
    return false;
  }
  p.client = socket(AF_UNIX, SOCK_STREAM, 0);
  if (p.client < 0 || connect(p.client, reinterpret_cast<sockaddr*>(&addr), sizeof addr) != 0) return false;
  p.server = accept(p.listener, nullptr, nullptr);
  unlink(path.c_str());
  return p.server >= 0;
}

std::string BaseName(const char* argv0) {
  std::string s = argv0;
  size_t slash = s.rfind('/');
  return slash == std::string::npos ? s : s.substr(slash + 1);
}

}  // namespace

int main(int, char** argv) {
  @autoreleasepool {
    char tmpl[] = "/tmp/pbh-peer.XXXXXX";
    const char* dir = mkdtemp(tmpl);
    CHECK(dir != nullptr);
    if (!dir) return pbh_test::TestExit("peer_verify");

    {
      Pair p;
      CHECK(Connect(p, dir));
      // The ad-hoc test binary is not Apple-anchored: rejected.
      CHECK(!pbh::MakeRequirementVerifierForTesting("anchor apple")->Accept(p.server));
      CHECK(!pbh::MakeRequirementVerifierForTesting(pbh::TeamRequirement("ABCDE12345"))->Accept(p.server));
      // The linker's ad-hoc signature names the output file: our own identifier is met.
      std::string ident = "identifier \"" + BaseName(argv[0]) + "\"";
      CHECK_CTX(pbh::MakeRequirementVerifierForTesting(ident)->Accept(p.server), ident.c_str());
      CHECK(!pbh::MakeRequirementVerifierForTesting("identifier \"not.this.binary\"")->Accept(p.server));
      // Unbuildable requirement: reject-all.
      CHECK(!pbh::MakeRequirementVerifierForTesting("this is not a requirement (")->Accept(p.server));
    }
    {
      // Not a socket: no audit token, rejected.
      int fds[2];
      CHECK(pipe(fds) == 0);
      std::string ident = "identifier \"" + BaseName(argv[0]) + "\"";
      CHECK(!pbh::MakeRequirementVerifierForTesting(ident)->Accept(fds[0]));
      close(fds[0]);
      close(fds[1]);
      // Closed fd.
      CHECK(!pbh::MakeRequirementVerifierForTesting(ident)->Accept(fds[0]));
      // A listening socket has no peer.
      Pair p;
      CHECK(Connect(p, dir));
      CHECK(!pbh::MakeRequirementVerifierForTesting(ident)->Accept(p.listener));
    }
    rmdir(dir);
  }
  return pbh_test::TestExit("peer_verify");
}
