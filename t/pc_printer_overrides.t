use Modern::Perl;
use Test::More tests => 16;
use Test::MockModule;
use Test::MockObject;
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

subtest '_clear_pc_printer_override' => sub {
    plan tests => 9;
    reset_store();
    $plugin->_set_pc_printer_override( 'pc2', 1, 'Printer B' );
    $plugin->_set_pc_printer_override( 'pc1', 2, 'Printer A2' );
    $plugin->_set_pc_printer_override( 'pc1', 1, 'Printer A1' );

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
    plan tests => 2;
    reset_store();
    $data{pc_printer_overrides} = 'not json';
    is_deeply( $plugin->_get_pc_printer_overrides, {}, 'invalid JSON gives an empty hash' );

    $data{pc_printer_overrides} = '["a"]';
    is_deeply( $plugin->_get_pc_printer_overrides, {}, 'non-object JSON gives an empty hash' );

};

subtest 'reports and forgetting are stored' => sub {
    reset_store();
    my %at = ( branch => 'CPL', register_id => 1, pc_id => 'a3f2a3f2a3f2a3f2' );
    $plugin->_record_till_report( { %at, hostname => 'PC1', printers => ['Fax'] } );
    ok( $plugin->_get_till_records->{CPL}{1}{pc1} );
    $plugin->_set_pc_printer_override( 'pc1', 1, 'Fax' );
    $plugin->_forget_pc( 'CPL', 1, 'pc1' );
    is_deeply( $plugin->_get_till_records, {} );
    is_deeply( $plugin->_get_pc_printer_overrides, {} );
};

subtest 'settings page values keep their names when nothing is stored yet' => sub {
    plan tests => 3;
    reset_store();

    my %params;
    my $template = Test::MockObject->new;
    $template->mock( param  => sub { shift; %params = @_ } );
    $template->mock( output => sub { '' } );

    # Koha's retrieve_data returns an empty list, not undef, for a missing key
    $plugin_mock->mock( retrieve_data           => sub { exists $data{ $_[1] } ? $data{ $_[1] } : () } );
    $plugin_mock->mock( retrieve_encrypted_data => sub { return } );
    $plugin_mock->mock( get_template            => sub { $template } );
    $plugin_mock->mock( output_html             => sub { } );
    $plugin_mock->mock( _get_till_view          => sub { ['view'] } );
    $plugin_mock->mock( _get_payment_type_view  => sub { [] } );

    $plugin->_output_configure( 1, {} );

    is_deeply(
        [ sort keys %params ],
        [   sort qw(errors certificate_file private_key_file certificate_upload_date private_key_upload_date
                certificate_expiry_date certificate_expires_soon certificate_expired tills debug_mode
                auto_submit_after_drawer availability_timeout_ms plugin_version
                restrict_printer_saving block_zero_sales drawer_button record_drawer_openings
                openssl_available dependency_warning dependency_message payment_types)
        ],
        'every value has its own name'
    );
    is_deeply( $params{tills}, ['view'], 'tills' );
    is( $params{certificate_expired}, undef, 'unset value stays undef' );
};

subtest 'who may save a printer choice' => sub {
    plan tests => 5;
    reset_store();

    my %has;
    my $auth = Test::MockModule->new('C4::Auth');
    $auth->mock( haspermission => sub { my ( $user, $need ) = @_; $has{$user}{ join ':', %$need } } );
    $has{registers}{'parameters:manage_cash_registers'} = 1;
    $has{plugins}{'plugins:configure'}                  = 1;

    ok( $plugin->_can_save_printer('anyone'), 'anyone, unless restricted' );
    $data{restrict_printer_saving} = 1;
    ok( !$plugin->_can_save_printer('anyone'),   'restricted: other staff may not' );
    ok( $plugin->_can_save_printer('registers'), 'restricted: cash register managers may' );
    ok( $plugin->_can_save_printer('plugins'),   'restricted: plugin configurers may' );
    ok( !$plugin->_can_save_printer(undef),      'restricted: nobody logged in may not' );
};

subtest 'the save route refuses staff who may not save' => sub {
    plan tests => 3;
    reset_store();
    require Koha::Plugin::Com::OpenFifth::QZTray::Controllers::Auth;

    $plugin_mock->mock( _can_save_printer => sub { 0 } );
    my %rendered;
    my $c = Test::MockObject->new;
    $c->mock( openapi     => sub { $c } );
    $c->mock( valid_input => sub { $c } );
    $c->mock( validation  => sub { $c } );
    $c->mock( param       => sub { { printer => 'Fax', register_id => '1', hostname => 'pc1' } } );
    $c->mock( stash       => sub { undef } );
    $c->mock( render      => sub { shift; %rendered = @_ } );

    Koha::Plugin::Com::OpenFifth::QZTray::Controllers::Auth::setPcPrinter($c);
    is( $rendered{status},           403,         'forbidden' );
    is( $rendered{json}{error_code}, 'FORBIDDEN', 'with a code' );
    ok( !$data{pc_printer_overrides}, 'nothing stored' );
    $plugin_mock->unmock('_can_save_printer');
};

subtest 'every API route needs a staff login' => sub {
    my $spec = decode_json( path($plugin_dir)->child('Koha/Plugin/Com/OpenFifth/QZTray/api/openapi.json')->slurp );
    plan tests => scalar keys %$spec;
    for my $route ( sort keys %$spec ) {
        my @open = grep {
            ( $spec->{$route}{$_}{'x-koha-authorization'}{permissions}{catalogue} // '' ) ne '1'
        } keys %{ $spec->{$route} };
        is_deeply( \@open, [], $route );
    }
};

subtest 'nothing left that calls removed code' => sub {
    plan tests => 1;
    ok( !$plugin->can('_log_connection_failure') );
};

subtest 'Epson TM-T88 models' => sub {
    my @models = ( '', 'II', 'III', 'IV', 'V', 'VI', 'VII' );
    plan tests => @models + 1;

    for my $model (@models) {
        my $code = $plugin->_get_printer_drawer_code("EPSON TM-T88$model Receipt");
        is_deeply( $code && $code->{bytes}, [ 27, 112, 48, 55, 121 ], "TM-T88$model opens the drawer" );
    }
    ok( $plugin->_is_supported_printer('Epson TM-T88III Receipt (Copy 1)'), 'whatever the case or copy number' );
};

subtest 'Bixolon SRP-330 and SRP-380 families' => sub {
    my @names = map { "BIXOLON SRP-$_" } '330', '330II', '330III', '332II', '332III', '380', '380II', '382', '382II';
    plan tests => scalar @names;

    for my $name (@names) {
        my $code = $plugin->_get_printer_drawer_code($name);
        is_deeply( $code && $code->{bytes}, [ 27, 112, 48, 55, 121 ], "$name opens the drawer" );
    }
};

subtest 'Citizen CT-S and CT-E series' => sub {
    my @names = (
        ( map { "Citizen CT-S$_" } '310', '310II', '601', '601II', '651', '651II', '801', '801II' ),
        'CT-S310II', 'CITIZEN CTS801',
        ( map { "Citizen CT-$_" } 'S851', 'S851II', 'S4000', 'E351' ),
        ( map { "CITIZEN CT$_" } 'S851', 'S4000', 'E351' ),
    );
    plan tests => scalar @names;

    # Their own pulse: Citizen wants an off time at least four times the on time
    for my $name (@names) {
        my $code = $plugin->_get_printer_drawer_code($name);
        is_deeply( $code && $code->{bytes}, [ 27, 112, 0, 50, 250 ], "$name opens the drawer" );
    }
};

subtest 'other Epson printers' => sub {
    my @names = (
        ( map { "EPSON TM-H6000$_ Receipt" } '', 'II', 'III', 'IV', 'V', 'VI' ),
        'EPSON TM-H6000IV Slip',
        ( map { "EPSON TM-T20$_ Receipt" } '', 'II', 'III', 'IV', 'X' ),
        ( map { "EPSON TM-T70$_ Receipt" } '', 'II' ),
        ( map { "EPSON TM-T82$_ Receipt" } '', 'II', 'III', 'IIIL', 'X' ),
        ( map { "EPSON TM-m30$_ Receipt" } '', 'II', 'III' ),
        ( map { "EPSON TM-T81$_ Receipt" } '', 'II', 'III' ),
        ( map { "EPSON TM-T83$_ Receipt" } '', 'II', 'III' ),
        ( map { "EPSON TM-m50$_ Receipt" } '', 'II' ),
        'EPSON TM-T(180dpi) Receipt6',
        'EPSON TM-T(203dpi) Receipt6',
    );
    plan tests => @names + 1;

    for my $name (@names) {
        my $code = $plugin->_get_printer_drawer_code($name);
        is_deeply( $code && $code->{bytes}, [ 27, 112, 48, 55, 121 ], "$name opens the drawer" );
    }
    ok( !$plugin->_is_supported_printer('EPSON TM-U220 Receipt'), 'models not listed are still unsupported' );
};
