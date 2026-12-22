use Modern::Perl;
use Test::More;
use Test::MockModule;
use Path::Tiny qw(path);

# Adapted from koha-plugin-template: core's wrapper, CSRF-safe forms and CSP
# nonces, so the settings page can't quietly drift back.

my $plugin_dir = $ENV{KOHA_PLUGIN_DIR} || '.';
unshift @INC, $plugin_dir;
my $module = 'Koha::Plugin::Com::OpenFifth::QZTray';
use_ok($module);

my $base = path($plugin_dir)->child('Koha/Plugin/Com/OpenFifth/QZTray');
my $tt   = $base->child('templates/configure.tt')->slurp_utf8;

like( $tt, qr/\[% WRAPPER 'wrapper-staff-tool-plugin\.inc' %\]/, "uses core's staff plugin wrapper" );
like( $tt, qr/\[% SET method = 'configure' %\]/,                 "sets the wrapper's method" );
like( $tt, qr/\[% SET plugin_title = /,                          "sets the wrapper's plugin_title" );
for my $skeleton (qw(doc-head-open.inc doc-head-close.inc header.inc intranet-bottom.inc admin-menu.inc)) {
    unlike( $tt, qr/\Q$skeleton\E/, "does not hand-build the page with $skeleton" );
}

my @untagged = grep { !/nonce=/ } $tt =~ /(<(?:script|style)\b[^>]*>)/g;
is_deeply( \@untagged, [], 'every <script> and <style> carries a CSP nonce' );
unlike( $tt, qr/\s on(?:click|change|submit|input|keyup|keydown|load)\s*=/i, 'no inline event handlers' );

my @forms = $tt =~ /(<form\b[^>]*>)/g;
is( scalar @forms, 1, 'one form' );
like( $forms[0], qr/method="post"/,                             'it submits by POST' );
like( $forms[0], qr{action="/cgi-bin/koha/plugins/run\.pl"},    'it has an explicit action' );
like( $tt, qr/\[% INCLUDE 'csrf-token\.inc' %\]/,               'it carries a CSRF token' );
like( $tt, qr/name="op" value="cud-save"/,                      'saving uses op=cud-save' );
like( $tt, qr/name="class" value="\[% CLASS \| html %\]"/,      'class field is escaped' );
like( $tt, qr/name="method" value="\[% METHOD \| html %\]"/,    'method field is escaped' );
unlike( $tt, qr/name="save"/,                                   'no save=1 flag' );
unlike( $tt, qr/data-toggle=|data-dismiss=|badge-(?:danger|warning|success|info|secondary)/,
    'no leftovers for Bootstrap before 5' );

{
    no strict 'refs';
    is( ${"${module}::MINIMUM_VERSION"}, '24.11.00', 'supports Koha from the 24.11 LTS' );
}

# The till configuration script is inline on every payment page
my $mock = Test::MockModule->new($module);
$mock->mock( retrieve_data => sub { return } );
my $context = Test::MockModule->new('C4::Context');
$context->mock( userenv => sub { {} } );

$mock->mock( _csp_nonce => sub { ' nonce="abc"' } );
like( $module->new->_generate_qz_js, qr/<script type="text\/javascript" nonce="abc">\s*\/\/ QZ Tray Configuration/,
    'inline till script carries the nonce' );

$mock->unmock('_csp_nonce');
$context->mock( preference => sub { '25.1100000' } );
is( $module->can('_csp_nonce')->(), q{}, 'no nonce before Koha 26.05' );

done_testing();
