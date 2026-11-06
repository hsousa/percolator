#!/usr/bin/env bash
# Sends JSON lines to the host socket and prints every reply line received
# within a bounded time. Never hangs: connect and read are time-boxed.
#   host-msg.sh [-w seconds] '<json>' ['<json>' ...]
# Without JSON arguments, lines are read from stdin. Default wait 3 s after the
# last send. PCEF_UNTIL=<regex> ends early on the first reply line matching it.
# Exit 0 on success, 3 if the host is not listening, 2 on usage.
# Env: PCEF_SOCKET (default ~/Library/Caches/percolator-spike/run/pcef.sock).
set -euo pipefail
wait=3
if [ "${1:-}" = "-w" ]; then
  wait="${2:?-w needs seconds}"
  shift 2
fi
sock="${PCEF_SOCKET:-$HOME/Library/Caches/percolator-spike/run/pcef.sock}"
if [ ! -S "$sock" ]; then
  echo "host-msg: no host socket at $sock (start it: scripts/run.sh host)" >&2
  exit 3
fi
if [ "$#" -eq 0 ]; then
  lines=()
  while IFS= read -r l; do [ -n "$l" ] && lines+=("$l"); done
  [ "${#lines[@]}" -gt 0 ] || { echo "usage: host-msg.sh [-w secs] '<json>'..." >&2; exit 2; }
  set -- "${lines[@]}"
fi
PCEF_WAIT="$wait" PCEF_SOCK="$sock" exec perl -e '
use strict; use warnings;
use IO::Socket::UNIX; use IO::Select; use Time::HiRes qw(time);
my $s = IO::Socket::UNIX->new(Type => SOCK_STREAM, Peer => $ENV{PCEF_SOCK}) or do {
  print STDERR "host-msg: cannot connect to $ENV{PCEF_SOCK}: $!\n"; exit 3 };
$s->autoflush(1);
$SIG{PIPE} = "IGNORE";
$SIG{ALRM} = sub { exit 0 };
alarm(int($ENV{PCEF_WAIT}) + 10);  # hard cap even if a write blocks
for my $line (@ARGV) { print $s $line, "\n"; }
my $sel = IO::Select->new($s);
my $deadline = time + $ENV{PCEF_WAIT};
my $buf = "";
while ((my $left = $deadline - time) > 0) {
  next unless $sel->can_read($left);
  my $n = sysread($s, my $chunk, 65536);
  last if !defined $n || $n == 0;
  $buf .= $chunk;
  while ($buf =~ s/^([^\n]*)\n//) {
    print "$1\n";
    exit 0 if length($ENV{PCEF_UNTIL} // "") && $1 =~ /$ENV{PCEF_UNTIL}/;
  }
}
print "$buf\n" if length $buf;
' -- "$@"
