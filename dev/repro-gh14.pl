#!/usr/bin/perl
# dev/repro-gh14.pl — standalone crash-stage harness for GH #14.
# Not a test file; deliberately NOT in MANIFEST.

use strict;
use warnings;
use Config;
use Getopt::Long;

my ($shape, $stack) = ('hash', 4 * 1024 * 1024);
GetOptions('shape=s' => \$shape, 'stack=i' => \$stack)
    or die "usage: $0 --shape hash|mixed|array|multikey|blessed --stack BYTES\n";

die "perl not built with ithreads (archname=$Config{archname})\n"
    unless $Config{useithreads};
require threads;

my $DEPTH = 30_000;

my %build = (
    hash     => sub { my $r = { x => undef }; my $c = $r;
                      for (1 .. $DEPTH) { my $n = { x => undef }; $c->{x} = $n; $c = $n }
                      return $r },
    array    => sub { my $r = []; my $c = $r;
                      for (1 .. $DEPTH) { my $n = []; $c->[0] = $n; $c = $n }
                      return $r },
    mixed    => sub { my $r = []; my $c = $r;
                      for (1 .. $DEPTH) { my $n = []; push @$c, { val => $n }; $c = $n }
                      return $r },
    multikey => sub { my $r = { tag => 0, next => undef }; my $c = $r;
                      for my $i (1 .. $DEPTH) {
                          my $n = { tag => $i, next => undef };
                          $c->{next} = $n; $c = $n;
                      }
                      return $r },
    blessed  => sub { my $r = bless { x => undef }, 'Deep::Node'; my $c = $r;
                      for (1 .. $DEPTH) {
                          my $n = bless { x => undef }, 'Deep::Node';
                          $c->{x} = $n; $c = $n;
                      }
                      return $r },
);

my $builder = $build{$shape}
    or die "unknown shape '$shape' (hash|mixed|array|multikey|blessed)\n";

sub walk {
    my ($s, $top) = @_;
    my $n = 0;
    while (1) {
        # Count links, not nodes, so every shape measures $DEPTH
        # (same edge-counting semantics as t/28-limited-stack.t).
        if    ($s eq 'hash')
            { last unless ref($top) eq 'HASH' && ref($top->{x}) eq 'HASH';
              $top = $top->{x} }
        elsif ($s eq 'blessed')
            { last unless ref($top) && ref($top->{x});
              $top = $top->{x} }
        elsif ($s eq 'array')
            { last unless ref($top) eq 'ARRAY' && ref($top->[0]) eq 'ARRAY';
              $top = $top->[0] }
        elsif ($s eq 'mixed')
            { last unless ref($top) eq 'ARRAY' && ref($top->[0]) eq 'HASH';
              $top = $top->[0]{val} }
        else
            { last unless ref($top) eq 'HASH' && ref($top->{next}) eq 'HASH';
              $top = $top->{next} }
        $n++;
    }
    return $n;
}

my $thr = threads->create({ stack_size => $stack }, sub {
    $| = 1;
    print "stage=BUILD\n";
    my $root = $builder->();
    print "stage=CLONE\n";
    require Clone;
    my $cloned = Clone::clone($root);
    print "stage=VERIFY\n";
    my $n = walk($shape, $cloned);
    print "stage=PREFREE measured=$n\n";
    undef $cloned;
    undef $root;
    print "stage=THREADDONE\n";
    return $n;
});
my $n = $thr ? $thr->join : undef;
print "stage=EXIT measured=", (defined $n ? $n : 'thread-create-failed'), "\n";
