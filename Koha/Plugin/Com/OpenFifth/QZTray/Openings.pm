package Koha::Plugin::Com::OpenFifth::QZTray::Openings;

# SPDX-License-Identifier: AGPL-3.0-or-later

use Modern::Perl;

use Koha::Cash::Register::Actions;
use Koha::Cash::Registers;
use Koha::Patrons;

=head1 NAME

Koha::Plugin::Com::OpenFifth::QZTray::Openings - drawer openings with no payment

=head1 DESCRIPTION

Each opening is a cash register action with no amount, so Koha's totals and
cashups are unaffected. The action code says what opened the drawer, and
whether the command reached the printer. Nothing can tell whether the drawer
itself opened.

=cut

my %CODE_FOR = (
    button    => 'DRAWER_BUTTON',       # "Open cash drawer"
    zero_sale => 'DRAWER_ZERO_SALE',    # a Point of sale totalling zero
    printer   => 'DRAWER_PRINTER',      # the test opening after "Change printer"
);
my $FAILED = '_FAILED';

my %SOURCE_FOR = reverse %CODE_FOR;

=head2 record

    record( { register_id => $id, source => 'button', sent => 1,
              branch => $branchcode, manager_id => $borrowernumber } );

Returns true if recorded. The register must be an open one of this library.

=cut

sub record {
    my ($args) = @_;

    my $code = $CODE_FOR{ $args->{source} // '' };
    return 0 unless $code && $args->{manager_id} && $args->{branch};

    my $register = Koha::Cash::Registers->find( $args->{register_id} );
    return 0
        unless $register && !$register->archived && $register->branch eq $args->{branch};

    $register->_result->add_to_cash_register_actions(
        {
            code       => $args->{sent} ? $code : $code . $FAILED,
            manager_id => $args->{manager_id},
            amount     => 0,
        }
    );
    return 1;
}

=head2 list

    my $openings = list( $from, $to );    # YYYY-MM-DD, inclusive

Newest first, at most 1000.

=cut

sub list {
    my ( $from, $to ) = @_;

    my @actions = Koha::Cash::Register::Actions->search(
        {
            code      => { -in => [ map { $_, $_ . $FAILED } sort values %CODE_FOR ] },
            timestamp => { -between => [ "$from 00:00:00", "$to 23:59:59" ] },
        },
        { order_by => { -desc => [ 'timestamp', 'id' ] }, rows => 1000 }
    )->as_list;

    my ( %registers, %staff, @openings );
    for my $action (@actions) {
        my $register = $registers{ $action->register_id } //= Koha::Cash::Registers->find( $action->register_id );
        my $manager  = $staff{ $action->manager_id }      //= Koha::Patrons->find( $action->manager_id );
        my $code     = $action->code;
        my $failed   = $code =~ s/\Q$FAILED\E\z//;

        push @openings,
            {
            timestamp => $action->timestamp,
            library   => $register ? $register->library->branchname : q{},
            register  => $register ? $register->name                : q{},
            staff     => $manager ? join( q{ }, grep { $_ } $manager->firstname, $manager->surname ) : q{},
            source    => $SOURCE_FOR{$code},
            sent      => $failed ? 0 : 1,
            };
    }
    return \@openings;
}

1;
