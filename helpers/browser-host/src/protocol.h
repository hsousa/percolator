// NDJSON codec for the daemon <-> host socket (#322). No CEF/AppKit; unit tested by tests/protocol_tests.cc.
// Swift peer: packages/PercolatorCore/Sources/PercolatorCore/Browser/BrowserHostProtocol.swift.
//   request (daemon -> host)  {"id":Int,"op":String,"tab":String?,"args":{String:String}}
//   reply   (host -> daemon)  {"id":Int,"ok":Bool,"code":String?,"message":String?,"result":{String:String}?}
//   event   (host -> daemon)  {"event":String,"tab":String?,"data":{String:String}}
#pragma once

#include <cstdint>
#include <map>
#include <string>

namespace pbh {

// Longest line (without its newline), same as BrowserHostCodec.maxLine.
inline constexpr size_t kMaxLine = size_t{32} << 20;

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

// For a line ParseRequest refused: the integer `id` of a top-level object, read up to the first error (keys before
// the id must be well-formed; a duplicate key stops the scan; a second "id" or a non-integer id = none). true + *id
// when found, so the host can answer `invalidRequest` instead of leaving the request unanswered.
bool PeekRequestId(const std::string& line, int64_t* id);

// One JSON object, no trailing newline (caller appends "\n"). Empty code/message/result are omitted. Strings are
// escaped (", \, control chars, DEL, U+2028/9) and invalid UTF-8 is replaced by U+FFFD, so the output never holds a
// raw control byte and always decodes in Swift.
std::string FormatReply(int64_t id, bool ok, const std::string& code, const std::string& message,
                        const std::map<std::string, std::string>& result);
// Empty tab omitted; data always present.
std::string FormatEvent(const std::string& event, const std::string& tab,
                        const std::map<std::string, std::string>& data);

}  // namespace pbh
