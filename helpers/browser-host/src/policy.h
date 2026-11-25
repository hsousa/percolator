// Page policy: pure URL classification for navigations (#322). No CEF/AppKit; unit tested by tests/policy_tests.cc.
// Rules (docs/internals/browser-host.md Policy): http/https, canonical file:/// (ADR 0022), about:blank for Person only; link-local blocked for
// both origins; private addresses and names blocked for Agent only, but for its one allowed host (ADR 0024). Hosts are parsed the way Chromium's
// URL parser (WHATWG) would, so encoded forms (decimal/octal/hex IPv4, IPv4-mapped IPv6, percent-encoding,
// fullwidth dots/digits, userinfo, trailing dot) classify by the address they reach. Anything the parser can't
// read unambiguously is BlockMalformed.
#pragma once

#include <string>
#include <string_view>

namespace pbh {

enum class Origin { Agent, Person };
enum class Verdict { Allow, BlockScheme, BlockLinkLocal, BlockLocalNetwork, BlockMalformed };

// Longest URL classified (Chromium's kMaxURLChars, 2 MiB); longer = BlockMalformed.
inline constexpr size_t kMaxUrlLength = 2 * 1024 * 1024;

// `allowed`: the one private host (a PrivateHostKey) an Agent may reach, "" = none (ADR 0024). Never relaxes
// link-local, malformed or scheme verdicts.
Verdict ClassifyUrl(const std::string& url, Origin origin, std::string_view allowed = {});

// The comparable key of an http(s) URL's private host ("localhost" for localhost, 127.0.0.1 and ::1); "" for a public,
// link-local, unreadable or non-http(s) URL.
std::string PrivateHostKey(const std::string& url);

// Chromium's canonical local file URL (ADR 0022): scheme `file` (case-insensitive), then `///` (empty host), no `\`.
// THE rule for ClassifyUrl and CdpSiteRefusal.
bool IsLocalFileUrl(std::string_view url);

// "scheme" | "link-local" | "local-network" | "malformed" | "" (Allow). Used as the `blocked` reply message.
const char* VerdictReason(Verdict v);

}  // namespace pbh
