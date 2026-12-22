use Modern::Perl;
use Test::More tests => 9;
use Test::MockModule;
use JSON::MaybeXS qw(decode_json encode_json);
use Path::Tiny qw(path);

# Same bootstrap as 00-load.t
my $plugin_dir = $ENV{KOHA_PLUGIN_DIR} || '.';
unshift @INC, $plugin_dir;
my $package_json = decode_json( path($plugin_dir)->child('package.json')->slurp );
my $plugin_module = $package_json->{plugin}->{module};
require_ok($plugin_module) or BAIL_OUT("Cannot load $plugin_module");

# In-memory plugin data store and a fake set of registers, so these tests
# exercise the plugin logic without touching the database.
my %data;
my @stored_keys;
my $plugin_mock = Test::MockModule->new($plugin_module);
$plugin_mock->mock( retrieve_data => sub { $data{ $_[1] } } );
$plugin_mock->mock(
    store_data => sub {
        my ( $self, $values ) = @_;
        for my $k ( keys %$values ) { $data{$k} = $values->{$k}; push @stored_keys, $k }
    }
);
$plugin_mock->mock( _log_event => sub { } );

{
    package Test::FakeRegister;
    sub new  { my ( $c, %a ) = @_; bless {%a}, $c }
    sub name { $_[0]{name} }
}
my %registers = (
    1 => Test::FakeRegister->new( name => 'Front desk' ),
    2 => Test::FakeRegister->new( name => 'Back office' ),
);
my $registers_mock = Test::MockModule->new('Koha::Cash::Registers');
$registers_mock->mock( find => sub { $registers{ $_[1] } } );

my $plugin = $plugin_module->new();

sub reset_store { %data = (); @stored_keys = () }

subtest '_sanitize_hostname' => sub {
    plan tests => 6;

    is( $plugin->_sanitize_hostname('TILL-PC_01.Example.org'), 'till-pc_01.example.org', 'lower-cased, valid characters kept' );
    is( $plugin->_sanitize_hostname(" PC<1>'\"; "),            'pc1',                    'unsafe characters and whitespace removed' );
    is( $plugin->_sanitize_hostname(undef),                     '',                       'undef gives empty string' );
    is( $plugin->_sanitize_hostname(''),                        '',                       'empty gives empty string' );
    is( $plugin->_sanitize_hostname('!!!'),                     '',                       'nothing usable gives empty string' );
    is( length $plugin->_sanitize_hostname( 'a' x 300 ),        255,                      'truncated to 255 characters' );
};

subtest '_set_pc_printer_override' => sub {
    plan tests => 14;
    reset_store();

    is( $plugin->_set_pc_printer_override( 'PC1', 1, 'BIXOLON SRP-350plus' ), 'BIXOLON SRP-350plus', 'returns the stored printer' );
    is_deeply(
        decode_json( $data{pc_printer_overrides} ),
        { pc1 => { 1 => 'BIXOLON SRP-350plus' } },
        'stored keyed by normalised hostname then register id'
    );

    $plugin->_set_pc_printer_override( 'pc2', 1, 'CITIZEN CBM1000 Type II' );
    $plugin->_set_pc_printer_override( 'pc1', 2, 'BIXOLON SRP-350plusIII' );
    is_deeply(
        decode_json( $data{pc_printer_overrides} ),
        {
            pc1 => { 1 => 'BIXOLON SRP-350plus', 2 => 'BIXOLON SRP-350plusIII' },
            pc2 => { 1 => 'CITIZEN CBM1000 Type II' },
        },
        'PCs and registers are independent of each other'
    );

    $plugin->_set_pc_printer_override( 'PC1', 1, 'BIXOLON SRP-350plusIII' );
    is( decode_json( $data{pc_printer_overrides} )->{pc1}{1}, 'BIXOLON SRP-350plusIII', 'setting again overwrites that PC/register only' );

    is( $plugin->_set_pc_printer_override( 'pc3', 1, q{Bad "name" <b>} ), 'Bad name b', 'printer name is sanitised' );

    reset_store();
    is( $plugin->_set_pc_printer_override( '',      1,       'P' ), undef, 'rejects an empty hostname' );
    is( $plugin->_set_pc_printer_override( undef,   1,       'P' ), undef, 'rejects an undefined hostname' );
    is( $plugin->_set_pc_printer_override( 'pc1',   'abc',   'P' ), undef, 'rejects a non-numeric register' );
    is( $plugin->_set_pc_printer_override( 'pc1',   undef,   'P' ), undef, 'rejects an undefined register' );
    is( $plugin->_set_pc_printer_override( 'pc1',   99,      'P' ), undef, 'rejects an unknown register' );
    is( $plugin->_set_pc_printer_override( 'pc1',   1,       '' ),  undef, 'rejects an empty printer' );
    is( $plugin->_set_pc_printer_override( 'pc1',   1,       undef ), undef, 'rejects an undefined printer' );
    is( $plugin->_set_pc_printer_override( 'pc1',   1,       q{<>"'} ), undef, 'rejects a printer that is empty once sanitised' );
    is_deeply( \@stored_keys, [], 'nothing was stored for invalid input' );
};

subtest 'overrides never touch the register-wide mapping' => sub {
    plan tests => 2;
    reset_store();
    $data{register_printer_mappings} = encode_json( { 1 => 'Admin Chosen Printer' } );

    $plugin->_set_pc_printer_override( 'pc1', 1, 'BIXOLON SRP-350plus' );
    $plugin->_clear_pc_printer_override( 'pc1', 1 );

    is( $data{register_printer_mappings}, encode_json( { 1 => 'Admin Chosen Printer' } ), 'register mapping unchanged' );
    ok( !( grep { $_ eq 'register_printer_mappings' } @stored_keys ), 'register_printer_mappings was never written' );
};

subtest '_clear_pc_printer_override and _get_pc_printer_override_list' => sub {
    plan tests => 11;
    reset_store();
    $plugin->_set_pc_printer_override( 'pc2', 1, 'Printer B' );
    $plugin->_set_pc_printer_override( 'pc1', 2, 'Printer A2' );
    $plugin->_set_pc_printer_override( 'pc1', 1, 'Printer A1' );

    is_deeply(
        $plugin->_get_pc_printer_override_list,
        [
            { hostname => 'pc1', register_id => 1, register_name => 'Front desk',  printer => 'Printer A1' },
            { hostname => 'pc1', register_id => 2, register_name => 'Back office', printer => 'Printer A2' },
            { hostname => 'pc2', register_id => 1, register_name => 'Front desk',  printer => 'Printer B' },
        ],
        'list is flat and sorted by hostname then register'
    );

    # An override for a register that has since been removed is still listed
    delete $registers{2};
    is( ( grep { $_->{register_id} == 2 } @{ $plugin->_get_pc_printer_override_list } )[0]{register_name},
        '(register removed)', 'overrides for removed registers are still listed so they can be cleared' );
    $registers{2} = Test::FakeRegister->new( name => 'Back office' );

    ok( $plugin->_clear_pc_printer_override( 'PC1', 2 ), 'clearing matches the hostname case-insensitively' );
    is_deeply( decode_json( $data{pc_printer_overrides} )->{pc1}, { 1 => 'Printer A1' }, 'only that register was removed from the PC' );

    ok( $plugin->_clear_pc_printer_override( 'pc1', 1 ), 'clearing the last register of a PC succeeds' );
    ok( !exists decode_json( $data{pc_printer_overrides} )->{pc1}, 'the empty PC entry is dropped' );
    is_deeply( [ keys %{ decode_json( $data{pc_printer_overrides} ) } ], ['pc2'], 'other PCs are untouched' );

    @stored_keys = ();
    ok( !$plugin->_clear_pc_printer_override( 'pc1', 1 ),    'clearing something already gone returns false' );
    ok( !$plugin->_clear_pc_printer_override( 'nope', 1 ),   'clearing an unknown PC returns false' );
    ok( !$plugin->_clear_pc_printer_override( 'pc2', 'x' ),  'clearing with an invalid register returns false' );
    is_deeply( \@stored_keys, [], 'nothing stored when nothing was removed' );
};

subtest 'corrupt stored data is tolerated' => sub {
    plan tests => 3;
    reset_store();
    $data{pc_printer_overrides} = 'not json';
    is_deeply( $plugin->_get_pc_printer_overrides, {}, 'invalid JSON gives an empty hash' );

    $data{pc_printer_overrides} = '["a"]';
    is_deeply( $plugin->_get_pc_printer_overrides, {}, 'non-object JSON gives an empty hash' );

    $data{pc_printer_overrides} = encode_json( { pc1 => 'oops', pc2 => { 1 => 'Printer' } } );
    is_deeply(
        [ map { $_->{hostname} } @{ $plugin->_get_pc_printer_override_list } ],
        ['pc2'],
        'malformed per-PC entries are skipped in the list'
    );
};

subtest '_sanitize_qz_version' => sub {
    plan tests => 6;

    is( $plugin->_sanitize_qz_version('2.2.4'),          '2.2.4',          'release' );
    is( $plugin->_sanitize_qz_version('2.2.4-SNAPSHOT'), '2.2.4-SNAPSHOT', 'suffix kept' );
    is( $plugin->_sanitize_qz_version(undef),            '',               'undef' );
    is( $plugin->_sanitize_qz_version('<script>'),       '',               'junk' );
    is( $plugin->_sanitize_qz_version("2.2.4\n<b>"),     '',               'trailing junk' );
    is( $plugin->_sanitize_qz_version( '2.' . '1' x 40 ), '',              'over-long' );
};

subtest 'QZ versions seen per register' => sub {
    plan tests => 6;
    reset_store();

    my %seen = ( branch_code => 'CPL', register_id => 1, printers => ['Fax'] );
    $plugin->_log_printer_discovery( { %seen, qz_version => '2.2.4', hostname => 'PC1' } );
    $plugin->_log_printer_discovery( { %seen, qz_version => '2.2.1' } );
    $plugin->_log_printer_discovery( {%seen} );

    my $register = $plugin->_get_printer_discovery->{CPL}{registers}{1};
    my $list     = $plugin->_format_qz_versions( $register->{qz_versions} );

    is_deeply( [ map { $_->{version} } @$list ],      [ '2.2.1', '2.2.4' ], 'every version is kept' );
    is_deeply( [ map { $_->{needs_update} } @$list ], [ 1,       0 ],       'old versions are flagged' );
    is_deeply( $list->[0]{hostnames}, [],      'no hostname from an old version' );
    is_deeply( $list->[1]{hostnames}, ['pc1'], 'hostname kept, normalised' );
    ok( $list->[0]{last_seen_formatted}, 'last seen is shown' );
    is_deeply( $plugin->_format_qz_versions(undef), [], 'no data gives an empty list' );
};

subtest 'QZ version on failure diagnostics' => sub {
    plan tests => 1;
    reset_store();

    $plugin->_log_connection_failure(
        { branch_code => 'CPL', register_id => 1, category => 'drawer', qz_version => '2.2.1' } );

    is( $plugin->_get_connection_failures->{CPL}{registers}{1}{categories}{drawer}{qz_version},
        '2.2.1', 'stored with the failure' );
};
