#!/usr/bin/perl

# Reproduces the measurements quoted in the PERFORMANCE section of the
# Clone POD: Clone::clone() against Storable::dclone() on the shapes
# most programs clone -- wide and flat, nested up to a few dozen
# levels -- plus deep chains around the level where the two cross over.
#
# Run it against a built Clone from the distribution root:
#
#   perl Makefile.PL && make
#   perl -Iblib/lib -Iblib/arch bench/clone-vs-storable.pl
#
# Storable refuses structures nested past $Storable::recursion_limit
# (512 levels by default), so every deep shape here stays under it;
# push it much further and dclone() dies while clone() keeps going --
# try it, that difference is the other half of the PERFORMANCE section.

use strict;
use warnings;

use Benchmark qw(cmpthese);
use Storable qw(dclone);
use Clone qw(clone);

# A chain of $levels nested hashes: { child => { child => ... } }.
sub deep_chain {
    my ($levels) = @_;
    my $node = { leaf => 'x' };
    for (2 .. $levels) {
        $node = { child => $node };
    }
    return $node;
}

my @shapes = (
    [ 'wide flat hash (1000 keys)' =>
      { map { ( "key$_" => $_ ) } 1 .. 1000 } ],
    [ 'wide flat array (1000 elements)' =>
      [ 1 .. 1000 ] ],
    [ 'hash of 100 small hashes (3 levels)' =>
      { map { ( "elem$_" => { map { ( $_ => $_ ) } 1 .. 10 } ) } 1 .. 100 } ],
    [ 'chain of 10 hashes'  => deep_chain(10) ],
    [ 'chain of 30 hashes'  => deep_chain(30) ],
    [ 'chain of 100 hashes' => deep_chain(100) ],
    [ 'chain of 200 hashes' => deep_chain(200) ],
);

for my $shape (@shapes) {
    my ($name, $data) = @$shape;
    print "\n== $name ==\n";
    cmpthese( -1, {
        'Clone::clone'     => sub { clone($data) },
        'Storable::dclone' => sub { dclone($data) },
    } );
}
