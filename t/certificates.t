use Modern::Perl;
use Test::More;
use Test::MockModule;
use Test::MockObject;
use File::Temp qw(tempdir);
use MIME::Base64 qw(decode_base64);
use Path::Tiny qw(path);

# Certificate upload checks and request signing. The CPAN modules they need are
# optional at runtime; CI installs them and sets REQUIRE_OPENSSL so that this
# file cannot silently skip there.
BEGIN {
    unless ( eval { require Crypt::OpenSSL::RSA; require Crypt::OpenSSL::X509; 1 } ) {
        die "REQUIRE_OPENSSL is set but the OpenSSL modules are missing: $@" if $ENV{REQUIRE_OPENSSL};
        plan skip_all => 'Crypt::OpenSSL::RSA and Crypt::OpenSSL::X509 are not installed';
    }
}

my $plugin_dir = $ENV{KOHA_PLUGIN_DIR} || '.';
unshift @INC, $plugin_dir;
my $module     = 'Koha::Plugin::Com::OpenFifth::QZTray';
my $controller = "${module}::Controllers::Auth";
use_ok($module);
use_ok($controller);

# Throwaway keys and certificates, made fresh so none are kept in the repository
my $dir = tempdir( CLEANUP => 1 );

sub make_pair {
    my ( $name, $bits, $days ) = @_;
    # openssl prints its key generation progress to stderr
    open my $stderr, '>&', \*STDERR or die $!;
    open STDERR, '>', "$dir/$name.log" or die $!;
    my $status = system( 'openssl', 'req', '-x509', '-newkey', "rsa:$bits", '-nodes', '-days', $days, '-subj',
        "/CN=$name", '-keyout', "$dir/$name.key", '-out', "$dir/$name.crt", '-batch' );
    open STDERR, '>&', $stderr or die $!;
    die "openssl failed for $name: " . path("$dir/$name.log")->slurp unless $status == 0;

    return ( path("$dir/$name.crt")->slurp, path("$dir/$name.key")->slurp );
}

my ( $cert, $key ) = make_pair( 'good', 2048, 365 );
my ( $soon_cert )  = make_pair( 'soon', 2048, 10 );
my ( $small_cert, $small_key ) = make_pair( 'small', 1024, 365 );

my %data;
my $mock = Test::MockModule->new($module);
$mock->mock( retrieve_data => sub { return exists $data{ $_[1] } ? $data{ $_[1] } : () } );
$mock->mock( store_data    => sub { %data = ( %data, %{ $_[1] } ) } );
$mock->mock( _log_event    => sub { } );
my $plugin = $module->new;

subtest 'certificate upload checks' => sub {
    %data = ();
    ok( $plugin->_validate_certificate($cert)->{valid}, 'a good certificate is accepted' );
    like( $data{certificate_expiry_date}, qr/\A\d{4}-\d{2}-\d{2}\z/, 'its expiry date is recorded' );
    ok( !$data{certificate_expired},      'not expired' );
    ok( !$data{certificate_expires_soon}, 'not expiring soon' );

    $plugin->_validate_certificate($soon_cert);
    ok( $data{certificate_expires_soon}, 'a certificate with 10 days left is flagged' );

    ok( !$plugin->_validate_certificate(q{})->{valid},            'empty' );
    ok( !$plugin->_validate_certificate('not a cert')->{valid},   'not PEM' );
    ok( !$plugin->_validate_certificate( 'x' x 20_000 )->{valid}, 'too large' );
    ok( !$plugin->_validate_certificate("-----BEGIN CERTIFICATE-----\nAAAA\n-----END CERTIFICATE-----\n")->{valid},
        'corrupt' );
    ok( $plugin->_parse_certificate_expiry('Jan  1 00:00:00 2001 GMT')->{expired}, 'a past date is expired' );
};

subtest 'private key upload checks' => sub {
    ok( $plugin->_validate_private_key($key)->{valid},              'a good key is accepted' );
    ok( !$plugin->_validate_private_key(q{})->{valid},              'empty' );
    ok( !$plugin->_validate_private_key('not a key')->{valid},      'not PEM' );
    ok( !$plugin->_validate_private_key( 'x' x 20_000 )->{valid},   'too large' );
    ok( $plugin->_validate_cert_key_pair( $cert, $key )->{valid},   'a matching pair is accepted' );
    ok( !$plugin->_validate_cert_key_pair( $cert, 'junk' )->{valid}, 'an unreadable key is rejected' );

TODO: {
        local $TODO = 'the key size check returns from its eval block, so it never takes effect';
        ok( !$plugin->_validate_private_key($small_key)->{valid}, 'a 1024 bit key is rejected' );
    }
TODO: {
        local $TODO = 'the pair check only parses both, it does not compare them';
        ok( !$plugin->_validate_cert_key_pair( $cert, $small_key )->{valid}, 'a mismatched pair is rejected' );
    }
};

sub call {
    my ( $action, $body ) = @_;
    my %response;
    my $c = Test::MockObject->new;
    $c->mock( openapi     => sub { $c } );
    $c->mock( valid_input => sub { $c } );
    $c->mock( validation  => sub { $c } );
    $c->mock( param       => sub { $body } );
    $c->mock( render      => sub { shift; %response = @_ } );
    $controller->can($action)->($c);
    return \%response;
}

subtest 'stored encrypted, then served and used to sign' => sub {
    %data = ();
    is( call('getCertificate')->{status}, 404, 'no certificate configured' );
    is( call( 'signMessage', { message => 'hello' } )->{status}, 404, 'no key configured' );

    ok( $plugin->store_encrypted_data( certificate_file => $cert ), 'certificate stored' );
    ok( $plugin->store_encrypted_data( private_key_file => $key ),  'key stored' );
    unlike( $data{private_key_file}, qr/PRIVATE KEY/, 'the key is not stored in the clear' );

    is( call('getCertificate')->{text}, $cert, 'the certificate is served' );

    my $signed = call( 'signMessage', { message => 'hello' } );
    is( $signed->{status}, 200, 'signed' );

    my $public = Crypt::OpenSSL::RSA->new_public_key( Crypt::OpenSSL::X509->new_from_string($cert)->pubkey );
    $public->use_sha1_hash;
    ok( $public->verify( 'hello', decode_base64( $signed->{text} ) ), 'the certificate verifies the signature' );

    is( call( 'signMessage', { message => q{} } )->{status}, 400, 'an empty message is refused' );
};

done_testing();
