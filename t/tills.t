use Modern::Perl;
use Test::More;
my $dir = $ENV{KOHA_PLUGIN_DIR} || '.';
unshift @INC, $dir;
require_ok('Koha::Plugin::Com::OpenFifth::QZTray::Tills');
my $T = 'Koha::Plugin::Com::OpenFifth::QZTray::Tills';
sub f { my $n = shift; no strict 'refs'; return &{"${T}::$n"}(@_) }

my $id  = 'a3f2a3f2a3f2a3f2';
my %at  = ( branch => 'CPL', register_id => 1, pc_id => $id );
my $now = 1_000_000_000;

subtest 'a named PC stays one row when it cannot connect' => sub {
    my ( $r, $o ) = ( {}, {} );
    is( f( 'record_report', $r, $o, { %at, hostname => 'TILL1', qz_version => '2.2.4', printers => ['Fax'], now => $now } ), 'till1' );
    is( f( 'record_failure', $r, $o, { %at, category => 'connection', error_message => 'x', now => $now + 5 } ), 'till1' );
    is_deeply( [ keys %{ $r->{CPL}{1} } ], ['till1'] );
    is( f( 'status', $r->{CPL}{1}{till1}, $now + 6 ), 'cannot_connect' );
    f( 'record_report', $r, $o, { %at, hostname => 'till1', qz_version => '2.2.4', printers => [], now => $now + 10 } );
    is( f( 'status', $r->{CPL}{1}{till1}, $now + 11 ), 'connected' );
};

subtest 'unnamed row merges into the hostname row with its choice' => sub {
    my ( $r, $o ) = ( {}, { "browser-$id" => { 1 => 'Printer A' } } );
    is( f( 'record_report', $r, $o, { %at, qz_version => '2.2.1', printers => ['Printer A'], now => $now } ), "browser-$id" );
    is( f( 'status', $r->{CPL}{1}{"browser-$id"}, $now ), 'update_qz' );
    f( 'record_report', $r, $o, { %at, hostname => 'till1', qz_version => '2.2.4', printers => ['Printer A'], now => $now + 1 } );
    is_deeply( [ keys %{ $r->{CPL}{1} } ], ['till1'] );
    is_deeply( $o, { till1 => { 1 => 'Printer A' } } );
    is( $r->{CPL}{1}{till1}{printers}{'Printer A'}{first_seen}, $now );
};

subtest 'an existing hostname choice wins over the browser one' => sub {
    my ( $r, $o ) = ( {}, { "browser-$id" => { 1 => 'Old' }, till1 => { 1 => 'Kept' } } );
    f( 'record_report', $r, $o, { %at, printers => [], now => $now } );
    f( 'record_report', $r, $o, { %at, hostname => 'till1', printers => [], now => $now } );
    is_deeply( $o, { till1 => { 1 => 'Kept' } } );
};

subtest 'no ID, bad values, no register' => sub {
    my ( $r, $o ) = ( {}, {} );
    is( f( 'record_failure', $r, $o, { branch => 'CPL', register_id => 1, pc_id => '<x>', category => 'connection', now => $now } ), 'unidentified' );
    is( f( 'clean_pc_id', 'short' ), '' );
    is( f( 'clean_version', '<b>' ), '' );
    f( 'record_report', $r, $o, { branch => 'CPL', register_id => '', pc_id => $id, printers => 'junk', now => $now } );
    ok( $r->{CPL}{none}{"browser-$id"} );
};

subtest 'drawer errors age out, old PCs are pruned' => sub {
    my ( $r, $o ) = ( {}, {} );
    f( 'record_report', $r, $o, { %at, qz_version => '2.2.4', printers => [], now => $now } );
    f( 'record_failure', $r, $o, { %at, category => 'drawer', now => $now } );
    my $pc = $r->{CPL}{1}{"browser-$id"};
    is( f( 'status', $pc, $now + 86_400 ),     'drawer_error' );
    is( f( 'status', $pc, $now + 8 * 86_400 ), 'connected' );
    f( 'prune', $r, $now + 31 * 86_400 );
    is_deeply( $r, {} );
};

subtest 'view' => sub {
    my ( $r, $o ) = ( {}, { till9 => { 1 => 'Gone' } } );
    f( 'record_report', $r, $o, { %at, printers => [ 'Good', 'Fax' ], now => $now } );
    f( 'record_report', $r, $o, { %at, register_id => 2, printers => ['Good'], now => $now } );
    my $view = f( 'build_view',
        registers => [ map { { id => $_, name => "R$_", branch_code => 'CPL', branch_name => 'Centre' } } 1, 2, 3 ],
        records => $r, overrides => $o, mappings => { 1 => 'Old default' },
        is_supported => sub { $_[0] ne 'Fax' }, now => $now );
    my ( $one, $two, $three ) = @{ $view->[0]{registers} };
    is_deeply( [ map { $_->{label} } @{ $one->{pcs} } ], [ 'till9', 'Unnamed (a3f2)' ] );
    is( $one->{pcs}[0]{status}, 'not_seen' );
    is_deeply( $one->{pcs}[1]{options}, [ { name => 'Good', missing => 0 } ] );
    is_deeply( $one->{default_options}, [ { name => 'Good', missing => 0 }, { name => 'Old default', missing => 1 } ] );
    is( scalar @{ $two->{pcs} }, 1 );
    is_deeply( $three->{pcs}, [] );
};

subtest 'a PC with only unsupported printers is a problem' => sub {
    my %records;
    for my $pc ( [ none => ['Fax'] ], [ some => [ 'Fax', 'Till' ] ], [ empty => [] ] ) {
        f( 'record_report', \%records, {},
            { %at, pc_id => '', hostname => $pc->[0], qz_version => '2.2.4', printers => $pc->[1], now => $now } );
    }
    my $view = f(
        'build_view',
        records      => \%records,
        overrides    => {},
        mappings     => {},
        registers    => [ { branch_code => 'CPL', id => 1, name => 'Desk' } ],
        is_supported => sub { $_[0] ne 'Fax' },
        now          => $now,
    );
    my %problem = map { $_->{key} => $_->{problem} } @{ $view->[0]{registers}[0]{pcs} };
    is_deeply( \%problem, { none => 1, some => 0, empty => 0 } );
};

subtest 'apply_changes only applies what the admin changed' => sub {
    my $m = { 1 => 'Till saved' };
    my $o = { till1 => { 1 => 'Till picked' } };
    my $n = f( 'apply_changes', {
        'default|1'  => '',  'orig|default|1'  => '',      # unchanged on the page
        'pc|1|till1' => '',  'orig|pc|1|till1' => '',      # unchanged, till saved meanwhile
        'pc|2|till1' => 'New<', 'orig|pc|2|till1' => '',
        'pc|1|unidentified' => 'X', 'orig|pc|1|unidentified' => '',
        'pc|x|till1' => 'X', 'orig|pc|x|till1' => '',
    }, $m, $o );
    is( $n, 1 );
    is_deeply( $m, { 1 => 'Till saved' } );
    is_deeply( $o, { till1 => { 1 => 'Till picked', 2 => 'New' } } );
    f( 'apply_changes', { 'pc|1|till1' => '', 'orig|pc|1|till1' => 'Till picked' }, $m, $o );
    is_deeply( $o, { till1 => { 2 => 'New' } } );
};

subtest 'key_for finds the named row for a browser ID' => sub {
    my ( $r, $o ) = ( {}, {} );
    f( 'record_report', $r, $o, { %at, hostname => 'till1', printers => [], now => $now } );
    is( f( 'key_for', $r, 'CPL', 1, '',      $id ),                'till1' );
    is( f( 'key_for', $r, 'CPL', 1, 'PC 9',  $id ),                'pc9' );
    is( f( 'key_for', $r, 'CPL', 2, '',      $id ),                "browser-$id" );
    is( f( 'key_for', $r, 'CPL', 2, '',      '<x>' ),              'unidentified' );
};

subtest 'repeats of the same news are not written again' => sub {
    my ( $r, $o ) = ( {}, {} );
    my %report = ( %at, hostname => 'till1', qz_version => '2.2.4', printers => [ 'A', 'B' ], now => $now );
    ok( !f( 'nothing_new', $r, 'report', {%report} ), 'first report' );
    f( 'record_report', $r, $o, {%report} );
    ok( f( 'nothing_new', $r, 'report', { %report, now => $now + 60 } ), 'same again' );
    ok( !f( 'nothing_new', $r, 'report', { %report, now => $now + 1000 } ),          'stale' );
    ok( !f( 'nothing_new', $r, 'report', { %report, printers => ['A'] } ),           'printers changed' );
    ok( !f( 'nothing_new', $r, 'report', { %report, qz_version => '2.2.5' } ),       'version changed' );
    ok( !f( 'nothing_new', $r, 'report', { %report, pc_id => 'bbbbbbbbbbbbbbbb' } ), 'new browser' );

    my %failure = ( %at, category => 'connection', error_message => 'x', now => $now + 10 );
    ok( !f( 'nothing_new', $r, 'failure', {%failure} ), 'first failure' );
    f( 'record_failure', $r, $o, {%failure} );
    ok( f( 'nothing_new', $r, 'failure', { %failure, now => $now + 70 } ), 'same failure again' );
    ok( !f( 'nothing_new', $r, 'failure', { %failure, category => 'drawer' } ), 'drawer failures always count' );
    ok( !f( 'nothing_new', $r, 'report', { %report, now => $now + 20 } ), 'recovery is always written' );
};

subtest 'report values are bounded' => sub {
    my ( $r, $o ) = ( {}, {} );
    f( 'record_report', $r, $o, { %at, printers => [ map {"P$_"} 1 .. 500 ], now => $now } );
    f( 'record_report', $r, $o, { %at, printers => [ 'x' x 1000 ], now => $now } );
    f( 'record_failure', $r, $o, { %at, category => 'x' x 1000, error_message => 'y' x 10_000, user_agent => 'z' x 10_000, now => $now } );
    my $pc = $r->{CPL}{1}{"browser-$id"};
    ok( keys %{ $pc->{printers} } <= 101, 'printer count capped' );
    ok( !( grep { length > 255 } keys %{ $pc->{printers} } ), 'name length capped' );
    is_deeply( [ keys %{ $pc->{failures} } ], ['other'], 'unknown category' );
    is( length $pc->{failures}{other}{error_message}, 500 );
    is( length $pc->{failures}{other}{user_agent},    500 );
};

done_testing;
