#!/usr/bin/env bash
# Samples the frontmost app (lsappinfo front) every 50 ms and fails if the
# CEF host ever becomes frontmost.
#   focus-watch.sh [--launch-viewer] [seconds]   (default 10 s)
# --launch-viewer: 0.5 s into the sampling, start the viewer through
# run.sh viewer (it spawns a host when none listens); PCEF_* pass through.
# Prints the frontmost-app timeline (changes only), the sample count and the
# worst gap between samples, and a count per bundle id; every sample goes to
# out/focus-watch.log. Exit 1 if the host was ever frontmost.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
launch=0
if [ "${1:-}" = --launch-viewer ]; then launch=1; shift; fi
mkdir -p "$here/out"
exec perl -MTime::HiRes=time,sleep -e '
  my ($secs, $launch, $run, $log) = @ARGV;
  my $forbidden = "dev.percolator.cef-spike.host";
  open(my $fh, ">", $log) or die "$log: $!";
  my ($start, $last, $n, $launched, $prev, $gap, %count) = (time, "", 0, 0, undef, 0);
  for (my $i = 0; ; $i++) {
    my $now = time;
    last if $now - $start >= $secs;
    if ($launch && !$launched && $now - $start >= 0.5) {
      $launched = 1;
      printf $fh "%.3f launch viewer\n", $now;
      system("$run viewer >/dev/null");
    }
    my $asn = `lsappinfo front 2>/dev/null`;
    chomp $asn;
    my ($id) = `lsappinfo info -only bundleid "$asn" 2>/dev/null` =~ /bundleID="([^"]*)"/;
    $id //= "?";
    my $t = time;
    $gap = $t - $prev if defined $prev && $t - $prev > $gap;
    $prev = $t;
    $n++;
    $count{$id}++;
    printf $fh "%.3f %s\n", $t, $id;
    if ($id ne $last) { printf "+%6.3fs front %s\n", $t - $start, $id; $last = $id; }
    my $next = $start + ($i + 1) * 0.05;
    my $wait = $next - time;
    sleep($wait) if $wait > 0;
  }
  printf "samples %d over %ss, worst gap %.0f ms\n", $n, $secs, $gap * 1000;
  printf "%6d %s\n", $count{$_}, $_ for sort { $count{$b} <=> $count{$a} } keys %count;
  if ($count{$forbidden}) { print "FAIL: $forbidden was frontmost\n"; exit 1; }
  print "ok: $forbidden never frontmost\n";
' "${1:-10}" "$launch" "$here/scripts/run.sh" "$here/out/focus-watch.log"
