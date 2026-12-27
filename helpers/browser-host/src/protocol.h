// NDJSON codec for the daemon <-> host socket (#322). No CEF/AppKit; unit tested by tests/protocol_tests.cc.
// Swift peer: packages/PercolatorCore/Sources/PercolatorCore/Browser/BrowserHostProtocol.swift.
//   request (daemon -> host)  {"id":Int,"op":String,"tab":String?,"args":{String:String}}
//   reply   (host -> daemon)  {"id":Int,"ok":Bool,"code":String?,"message":String?,"result":{String:String}?}
//   event   (host -> daemon)  {"event":String,"tab":String?,"data":{String:String}}
#pragma once

#include <cstdint>
#include <map>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

namespace pbh {

// Longest line (without its newline), same as BrowserHostCodec.maxLine.
inline constexpr size_t kMaxLine = size_t{32} << 20;

// Longest line of any op but `cdp` (the `calls` budget plus headroom). ParseRequest refuses longer ones once it knows
// the op; the host answers invalidRequest (PeekRequestId) and keeps the connection.
inline constexpr size_t kMaxNonCdpLine = size_t{2} << 20;
// Longest line before authentication; enforced by the socket layer (a longer line closes the connection).
inline constexpr size_t kMaxPreAuthLine = 512;
// `args` bounds, enforced by ParseRequest: keys, key bytes, value bytes (decoded). Exceptions: key `calls` up to
// kMaxCallsValue, and for op `cdp` key `m` up to the line cap.
inline constexpr size_t kMaxArgKeys = 32;
inline constexpr size_t kMaxArgKeyLength = 64;
inline constexpr size_t kMaxArgValue = size_t{64} << 10;
inline constexpr size_t kMaxCallsValue = (size_t{11} << 20) / 10;  // 1.1 MiB

struct Request {
  int64_t id = 0;  // Swift Int (64-bit)
  std::string op, tab;  // tab empty = absent (or null)
  std::map<std::string, std::string> args;
};

// One line, optionally ending in "\n" or "\r\n". Strict RFC 8259 + valid UTF-8. Requires integer `id` (int64 range)
// and non-empty string `op`; `tab` string or null; `args` object of string values (absent = empty). Unknown fields
// (any JSON value, nesting <= 64) ignored. Rejects: over kMaxLine, duplicate keys, lone surrogates, a raw newline
// inside the line, trailing data. On false, *out is unspecified.
bool ParseRequest(const std::string& line, Request* out);

// Also refuses (after the op is known): a non-`cdp` line over kMaxNonCdpLine, more than kMaxArgKeys args, a key over
// kMaxArgKeyLength bytes, a value over kMaxArgValue bytes (`calls` over kMaxCallsValue; `m` of a `cdp` op is only
// bounded by kMaxLine).
//
// For a line ParseRequest refused: the integer `id` of a top-level object, read up to the first error (keys before
// the id must be well-formed; a duplicate key stops the scan; a second "id" or a non-integer id = none). true + *id
// when found, so the host can answer `invalidRequest` instead of leaving the request unanswered.
bool PeekRequestId(const std::string& line, int64_t* id);

// The first line of a connection: op `auth` with exactly one arg `token` of 64 lowercase hex digits (the same rules as
// ParseRequest). Returns the token, else nullopt.
std::optional<std::string> ParseAuth(const std::string& line);

// One JSON object, no trailing newline (caller appends "\n"). Empty code/message/result are omitted. Strings are
// escaped (", \, control chars, DEL, U+2028/9) and invalid UTF-8 is replaced by U+FFFD, so the output never holds a
// raw control byte and always decodes in Swift.
std::string FormatReply(int64_t id, bool ok, const std::string& code, const std::string& message,
                        const std::map<std::string, std::string>& result);
// Empty tab omitted; data always present.
std::string FormatEvent(const std::string& event, const std::string& tab,
                        const std::map<std::string, std::string>& data);

// One JSON string literal (quotes included), escaped like FormatEvent's values (invalid UTF-8 -> U+FFFD). For event
// values that carry a JSON list (#344: menu items, extensions, permission kinds).
std::string JsonQuote(std::string_view s);

// A JSON array of strings, strict like ParseRequest (valid UTF-8, no lone surrogates, nothing after it), at most
// `max_items` items of at most `max_item_bytes` decoded bytes each (#344: `answer` paths). On false, *out is unchanged.
bool ParseStringArray(const std::string& json, size_t max_items, size_t max_item_bytes, std::vector<std::string>* out);

// One JSON object of string values, strict like ParseRequest's `args` (no duplicate keys, nothing after it) (#1643: a page
// script's answer). On false, *out is unspecified.
bool ParseStringObject(const std::string& json, std::map<std::string, std::string>* out);

}  // namespace pbh
