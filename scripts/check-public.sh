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

# Keep private names out of this source. Each entry is a lowercase ASCII
# substring length and SHA-256. Scan inside longer slugs and usernames too.
my %deny;
while (<DATA>) {
    my ($length, $hash) = split;
    $deny{$length}{$hash} = 1;
}
sub finding {
    my ($line) = @_;
    return 'absolute home path' if $line =~ m{/[u]sers/}i;
    return 'possible credential' if $line =~ /(?:sk-|AIza)[A-Za-z0-9_-]{12,}/;
    for my $word (lc($line) =~ /([a-z0-9-]{7,})/g) {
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
print "[OK] $count tracked files scanned, zero matches\n";
__DATA__
11 6ce41f65dfc46a150c04ec39590b4f36952c522aa3343b9c936c730b8d5236a9
16 939807ed3b237f7c2025879a20d291dd0b86a8867b0dfbf2cd2e080b2bab3d46
10 483781e45c54f4150c9e50bb8a1762da8e36b1fb4f67ab8811fa646a25e23b61
18 e4d7344cf67f41320ea85cb27e5136b85815530116de933fad17bf21ab70a970
17 b7a4907924cc5d01a848e60473ef8370272144c35adc146de3ac484e8c29cc19
7 59ca00bffaa8efac83382f109a796923991f4cdcc1ad983ef153f044b73c25bf
11 f725e61b8c520259b3d4330fc16fceb6745300f8a0dee1bcdac6c6d602cfde6d
10 0f68af36beac8362d772e5160077dcdbe656bec26eee19f450adcdbecce8459b
10 16db67bf7157973b73ab8e4a9492339c6b6c7876567666843eb0e6a4160a3f68
9 8cd38f36b28582e8b7c812a01264dd9a617e493e4449d572a020e52caff55a48
13 f9f1886f6a75cf8fe4b65496e5626436c8349f3860327489222140997213aad8
18 6250e906ffa8b1c8f07dc9b217ac54a0815114113fc0c6e4121832520bfbadaf
14 e5c255e27497b6e0a1c6bf95e886b106356d80d095f2072e45c331891705c2f4
13 2fc65ab3968b356c0a91938dc334d2254a5507d91bb51ff6e26b618fc0cb36bc
PERL
