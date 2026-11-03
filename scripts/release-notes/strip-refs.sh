#!/usr/bin/env bash
# Strips trailing references from public release notes: "(#123)", "(#123, #456)", a commit hash "(9a876e1)" (7-40
# lowercase hex) or a mix "(#12, abc1234)". Reads stdin, writes stdout.
# Stored notes keep their refs for traceability; only public exports (read.sh without private) strip.
sed -E 's/[[:space:]]*\((#[0-9]+|[0-9a-f]{7,40})(,[[:space:]]*(#[0-9]+|[0-9a-f]{7,40}))*\)[[:space:]]*$//'
