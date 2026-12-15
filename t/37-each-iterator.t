#!/usr/bin/perl

use strict;
use warnings;
use Test::More tests => 10;
use Clone qw(clone);

# hv_store_cloned() -- the single helper that walks the *source* hash for
# both the recursive path and the past-MAX_DEPTH queue path -- calls
# hv_iterinit()/hv_iternext() on that hash. That is the same cursor each()
# uses, so cloning a hash, or anything that happens to contain it, silently
# rewound a caller sitting in the middle of an each() loop over it. The
# visible symptom is keys being handed out twice (and, with a delete/insert
# in the loop body, potentially never terminating).

# Walk %h with each(), cloning something mid-loop, and report every key
# each() handed us. $make_arg builds the thing we pass to clone().
sub keys_seen_while_cloning {
    my ($h, $make_arg) = @_;
    my @seen;
    while (my ($k) = each %$h) {
        push @seen, $k;
        clone($make_arg->()) if @seen == 1;
        last if @seen > 20;    # guard against a runaway rewind
    }
    return \@seen;
}

my $is_limited_stack = ($^O eq 'MSWin32' || $^O eq 'cygwin');
my $deep_target      = $is_limited_stack ? 2100 : 4100;

{
    my %h = map { ("k$_" => $_) } 1 .. 5;
    my $seen = keys_seen_while_cloning(\%h, sub { \%h });
    is(scalar @$seen, 5, 'cloning a hash mid-each() does not rewind its iterator');
    is_deeply([sort @$seen], [sort keys %h], 'each() still visited every key exactly once');
}

{
    # Same hash, reached as a nested value rather than the clone root.
    my %inner = (a => 1, b => 2, c => 3);
    my $outer = { payload => \%inner };
    my $seen = keys_seen_while_cloning(\%inner, sub { $outer });
    is(scalar @$seen, 3, 'cloning a structure containing the hash does not rewind it');
}

{
    # Past MAX_DEPTH clone() switches to the heap work-queue cloner, which
    # fills nested hashes through the same hv_store_cloned() helper (with a
    # non-NULL queue) -- the same single hv_iterinit() site as above.
    my %inner = (a => 1, b => 2, c => 3);
    my $deep  = \%inner;
    $deep = { next => $deep } for 1 .. $deep_target;

    my $seen = keys_seen_while_cloning(\%inner, sub { $deep });
    is(scalar @$seen, 3, 'iterative deep clone does not rewind a nested hash iterator');
}

{
    # The restored cursor must still be usable: finish the loop, then
    # confirm a fresh each() walk starts from scratch.
    my %h = map { ("k$_" => $_) } 1 .. 4;
    keys_seen_while_cloning(\%h, sub { \%h });
    my @fresh;
    push @fresh, $_ while defined($_ = each %h);
    is(scalar @fresh, 4, 'a later each() walk over the cloned hash is unaffected');
}

{
    # delete() of the key just handed out is perl's supported way to empty
    # a hash mid-loop: the entry is unlinked but kept alive (a "lazy
    # delete") because HvEITER still points at it -- and hv_iterinit()
    # would free it. Cloning in that state must keep the entry alive and
    # put it back, so the caller's loop continues right after it.
    my %h = map { ("k$_" => $_) } 1 .. 6;
    my @seen;
    while (my ($k) = each %h) {
        delete $h{$k};      # the current entry becomes a lazy delete
        push @seen, $k;
        clone(\%h);
        last if @seen > 20;
    }
    is(scalar @seen, 6, 'clone() during a delete-during-each() loop is safe');
    is_deeply([sort @seen], [sort map {"k$_"} 1 .. 6],
              'every key still seen exactly once despite clone() between delete and next each()');
}

{
    # The complementary order: clone while the entry is still live, then
    # delete it.
    my %h = (a => 1, b => 2, c => 3, d => 4);
    my @seen;
    while (my ($k) = each %h) {
        push @seen, $k;
        clone(\%h);
        delete $h{$k};
        last if @seen > 20;
    }
    is_deeply([sort @seen], [qw(a b c d)],
              'clone() before a delete-during-each() delete is safe');
}

{
    # A croak inside the walk (here: a tie's FETCH that dies on demand)
    # must not leave the caller's iterator rewound or stuck mid-hash: the
    # cursor goes back while the die unwinds, so each() resumes where it
    # was. The tie tracks the position through the $last key NEXTKEY
    # receives, exactly as pp_each resumes it after the restore.
    my @keys = qw(a b c d);
    my @seen;
    my @died;
    tie my %h, 'FetchDiesTie', \@keys;
    my $tie = tied %h;
    while (my ($k) = each %h) {
        push @seen, $k;
        $tie->{dies} = 1;
        push @died, $k unless eval { clone(\%h); 1 };
        $tie->{dies} = 0;
        last if @seen > 20;
    }
    is_deeply(\@seen, \@keys, 'croak during the clone walk leaves the each() loop intact');
    is_deeply(\@died, \@keys, 'the tie FETCH died on every clone (self-check)');
}

package FetchDiesTie;

sub TIEHASH { my ($class, $keys) = @_; bless { keys => $keys, dies => 0 }, $class }

# FIRSTKEY/NEXTKEY locate the position from the $last key each() passes,
# so the walk stays correct whatever order the buckets hand out and even
# after the clone's own FIRSTKEY ran in between.
sub FIRSTKEY { my $self = shift; return $self->NEXTKEY(undef); }

sub NEXTKEY {
    my ($self, $last) = @_;
    my $keys = $self->{keys};
    my $start = 0;
    if (defined $last) {
        my $i = 0;
        ++$i while $i < @$keys && $keys->[$i] ne $last;
        $start = $i + 1;
    }
    return $start < @$keys ? $keys->[$start] : ();
}

sub FETCH { die "boom\n" if $_[0]->{dies}; return 1 }

__END__
