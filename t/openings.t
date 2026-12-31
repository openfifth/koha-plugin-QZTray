use Modern::Perl;
use Test::More tests => 6;
use Test::MockModule;
use Test::MockObject;
use JSON::MaybeXS qw(decode_json);
use Path::Tiny qw(path);

my $plugin_dir = $ENV{KOHA_PLUGIN_DIR} || '.';
unshift @INC, $plugin_dir;
require_ok('Koha::Plugin::Com::OpenFifth::QZTray::Openings');
my $openings = 'Koha::Plugin::Com::OpenFifth::QZTray::Openings';

# A register that keeps the actions added to it, so nothing touches the database
my @added;
my %registers = ( 1 => fake_register( 'CPL', 0 ), 2 => fake_register( 'MPL', 0 ), 3 => fake_register( 'CPL', 1 ) );

sub fake_register {
    my ( $branch, $archived ) = @_;
    my $result = Test::MockObject->new;
    $result->mock( add_to_cash_register_actions => sub { push @added, $_[1]; return 1 } );
    my $register = Test::MockObject->new;
    $register->mock( branch   => sub { $branch } );
    $register->mock( archived => sub { $archived } );
    $register->mock( _result  => sub { $result } );
    return $register;
}
my $registers_mock = Test::MockModule->new('Koha::Cash::Registers');
$registers_mock->mock( find => sub { $registers{ $_[1] } } );

my %ok = ( register_id => 1, source => 'button', sent => 1, branch => 'CPL', manager_id => 7 );

subtest 'recording an opening' => sub {
    my @codes = (
        [ 'button',    1, 'DRAWER_BUTTON' ],
        [ 'button',    0, 'DRAWER_BUTTON_FAILED' ],
        [ 'zero_sale', 1, 'DRAWER_ZERO_SALE' ],
        [ 'zero_sale', 0, 'DRAWER_ZERO_SALE_FAILED' ],
        [ 'printer',   1, 'DRAWER_PRINTER' ],
        [ 'printer',   0, 'DRAWER_PRINTER_FAILED' ],
    );
    plan tests => 3 * @codes;
    for my $case (@codes) {
        my ( $source, $sent, $code ) = @$case;
        @added = ();
        ok( $openings->can('record')->( { %ok, source => $source, sent => $sent } ), "$code recorded" );
        is_deeply( \@added, [ { code => $code, manager_id => 7, amount => 0 } ], "$code: no money, staff noted" );
        cmp_ok( length $code, '<=', 24, "$code fits the column" );
    }
};

subtest 'openings that are refused' => sub {
    my %bad = (
        'unknown source'            => { source      => 'cashup' },
        'no such register'          => { register_id => 99 },
        "another library's register" => { register_id => 2 },
        'archived register'         => { register_id => 3 },
        'no staff member'           => { manager_id  => undef },
        'no library'                => { branch      => undef },
    );
    plan tests => 2 * keys %bad;
    for my $name ( sort keys %bad ) {
        @added = ();
        ok( !$openings->can('record')->( { %ok, %{ $bad{$name} } } ), "$name refused" );
        is( scalar @added, 0, "$name: nothing stored" );
    }
};

subtest 'the route checks the CSRF token and takes staff and library from the session' => sub {
    plan tests => 8;
    require Koha::Plugin::Com::OpenFifth::QZTray::Controllers::Auth;

    my %token_args;
    my $valid_token = 1;
    my $token = Test::MockModule->new('Koha::Token');
    $token->mock( check_csrf => sub { %token_args = %{ $_[1] }; return $valid_token } );
    my $auth = Test::MockModule->new('C4::Auth');
    $auth->mock(
        get_session => sub {
            my $session = Test::MockObject->new;
            $session->mock( param => sub { $_[1] eq 'branch' ? 'CPL' : undef } );
            return $session;
        }
    );

    my %rendered;
    my $user = Test::MockObject->new;
    $user->mock( borrowernumber => sub { 7 } );
    my $headers = Test::MockObject->new;
    $headers->mock( header => sub { 'the-token' } );
    my $req = Test::MockObject->new;
    $req->mock( headers => sub { $headers } );
    my $c = Test::MockObject->new;
    $c->mock( openapi     => sub { $c } );
    $c->mock( valid_input => sub { $c } );
    $c->mock( validation  => sub { $c } );
    # staff and library in the body must be ignored
    $c->mock( param  => sub { { register_id => 1, source => 'button', sent => 1, manager_id => 99, branch => 'MPL' } } );
    $c->mock( req    => sub { $req } );
    $c->mock( cookie => sub { 'the-session' } );
    $c->mock( stash  => sub { $user } );
    $c->mock( render => sub { shift; %rendered = @_ } );

    my $route = \&Koha::Plugin::Com::OpenFifth::QZTray::Controllers::Auth::recordOpening;

    @added = ();
    $route->($c);
    is( $rendered{status}, 201, 'recorded' );
    is_deeply( \%token_args, { session_id => 'the-session', token => 'the-token' }, 'token checked against the session' );
    is( $added[0]{manager_id}, 7,  'the logged-in staff member' );
    is( scalar @added,         1,  'once' );

    @added       = ();
    $valid_token = 0;
    $route->($c);
    is( $rendered{status}, 403, 'bad token refused' );
    is( scalar @added,     0,   'nothing stored' );

    $valid_token = 1;
    $c->mock( param => sub { { register_id => 2, source => 'button', sent => 1 } } );
    $route->($c);
    is( $rendered{status}, 400, "another library's register refused" );
    is( scalar @added,     0,   'nothing stored' );
};

subtest 'the route needs permission to take payments' => sub {
    plan tests => 1;
    my $spec = decode_json( path($plugin_dir)->child('Koha/Plugin/Com/OpenFifth/QZTray/api/openapi.json')->slurp );
    is_deeply(
        $spec->{'/record-opening'}{post}{'x-koha-authorization'}{permissions},
        { catalogue => '1', cash_management => 'takepayment' }
    );
};

subtest 'the payment types offered on the configuration page' => sub {
    plan tests => 1;
    require Koha::Plugin::Com::OpenFifth::QZTray;

    my $value = sub {
        my %v = @_;
        my $av = Test::MockObject->new;
        $av->mock( authorised_value => sub { $v{code} } );
        $av->mock( lib              => sub { $v{lib} } );
        return $av;
    };
    my $avs = Test::MockModule->new('Koha::AuthorisedValues');
    $avs->mock(
        search => sub {
            my $list = Test::MockObject->new;
            $list->mock(
                as_list => sub {
                    ( $value->( code => 'CARD', lib => 'Card' ), $value->( code => 'CASH', lib => 'Cash' ),
                        $value->( code => 'SIP00', lib => 'SIP cash' ) );
                }
            );
            return $list;
        }
    );
    my $mock = Test::MockModule->new('Koha::Plugin::Com::OpenFifth::QZTray');
    $mock->mock( retrieve_data => sub { $_[1] eq 'no_drawer_payment_types' ? '["CARD"]' : undef } );

    is_deeply(
        Koha::Plugin::Com::OpenFifth::QZTray->new->_get_payment_type_view,
        [   { code => 'CARD', label => 'Card', opens => 0 },
            { code => 'CASH', label => 'Cash', opens => 1 },
            { code => 'AC',   label => 'Account credit (refunds)', opens => 1 },
        ],
        'SIP types are left out, as staff cannot pick them'
    );
};
