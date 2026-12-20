#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
exec /usr/bin/perl - "$@" <<'PERL'
use strict;
use warnings;
use Digest::SHA qw(sha256_hex);

die "Usage: check-public.sh [--strict]\n" if @ARGV > 1 || (@ARGV && $ARGV[0] ne '--strict');
my $strict = @ARGV;
my %internal = map { $_ => 1 } qw(BIBLE.md studio.json PUBLIC-RELEASE-CHECKLIST.md);

# Private names never belong in this repository, not even as fingerprints.
# A maintainer can keep them in a local file outside the checkout, one name per
# line (letters, digits or hyphens). A "length sha256" line also works.
# CI has no such file and still checks home paths and credentials.
my $names = $ENV{JARVIS_PRIVATE_NAMES} // "$ENV{HOME}/.config/jarvis/private-names";
my (%deny, $private);
if (-e $names) {
    open my $fh, '<', $names or die "Cannot read the private name list\n";
    while (<$fh>) {
        s/^\s+|\s+$//g;
        next if !length || /^#/;
        my ($length, $hash) = /^(\d+) ([0-9a-f]{64})$/ ? ($1, $2)
            : /^[a-z0-9-]+$/i ? (length, sha256_hex(lc)) : (0, '');
        die "Line $. of the private name list is not usable\n" if $length < 4;
        $deny{$length}{$hash} = 1;
        $private++;
    }
    close $fh or die "Cannot finish reading the private name list\n";
}
sub finding {
    my ($line) = @_;
    return 'absolute home path' if $line =~ m{/[u]sers/}i;
    return 'possible credential' if $line =~ /(?:sk-|AIza)[A-Za-z0-9_-]{12,}/;
    for my $word (lc($line) =~ /([a-z0-9-]{4,})/g) {
        for my $n (keys %deny) {
            for (my $i = 0; $i + $n <= length($word); $i++) {
                return 'private name' if $deny{$n}{sha256_hex(substr($word, $i, $n))};
            }
        }
    }
    return '';
}
open my $files, '-|', 'git', 'ls-files', '-z' or die "Cannot list tracked files\n";
my ($count, $hits) = (0, 0);
while (defined(my $path = do { local $/ = "\0"; <$files> })) {
    chop $path;
    next if !$strict && $internal{$path};
    $count++;
    if (finding($path)) {
        warn "[FIX] Sensitive filename at tracked entry $count\n";
        $hits++;
        next;
    }
    die "Unsupported tracked entry: $path\n" if -l $path || !-f $path;
    open my $fh, '<', $path or die "Cannot read $path\n";
    my $line = 0;
    while (<$fh>) {
        $line++;
        if (my $reason = finding($_)) {
            warn "[FIX] $path:$line ($reason)\n";
            $hits++;
        }
    }
    close $fh or die "Cannot finish reading $path\n";
}
close $files or die "git ls-files failed\n";
die "No tracked files\n" unless $count;
exit 1 if $hits;
print "[OK] $count tracked files scanned, zero matches",
    $private ? " ($private private names checked)\n" : " (no local private name list)\n";
PERL
