use Modern::Perl;
use Test::More;
use CGI;
use JSON::MaybeXS qw(decode_json);
use Path::Tiny qw(path);

# Adapted from koha-plugin-template: nothing may change unless the request is a
# POST (which Koha's CSRF protection covers) carrying the expected cud- op.

my $plugin_dir = $ENV{KOHA_PLUGIN_DIR} || '.';
unshift @INC, $plugin_dir;

my $package_json  = decode_json( path($plugin_dir)->child('package.json')->slurp );
my $plugin_module = $package_json->{plugin}->{module};
use_ok($plugin_module);

my ( $rendered, $redirected, @stored, @forgotten );
{
    no strict 'refs';
    no warnings 'redefine';
    *{"${plugin_module}::check_dependencies"}           = sub { { all_available => 1 } };
    *{"${plugin_module}::validate_encryption_setup"}    = sub { 1 };
    *{"${plugin_module}::migrate_to_encrypted_storage"} = sub { };
    *{"${plugin_module}::_output_configure"}            = sub { $rendered++ };
    *{"${plugin_module}::_forget_pc"}                   = sub { shift; push @forgotten, [@_] };
    *{"${plugin_module}::store_data"}                   = sub { push @stored, $_[1] };
    *{"${plugin_module}::retrieve_data"}                = sub { return };
    *{"${plugin_module}::retrieve_encrypted_data"}      = sub { return };
    *{"${plugin_module}::_log_event"}                   = sub { };
    *CGI::redirect = sub { $redirected++; return q{} };
}

sub run_configure {
    my ( $method, $query ) = @_;
    local $ENV{REQUEST_METHOD} = $method;
    my $plugin = $plugin_module->new( { cgi => CGI->new($query) } );
    ( $rendered, $redirected, @stored, @forgotten ) = ( 0, 0 );
    $plugin->configure;
    return { rendered => $rendered, redirected => $redirected, stored => [@stored], forgotten => [@forgotten] };
}

my $attack = 'auto_submit_after_drawer=1';

for my $case (
    [ 'GET with save=1',                    'GET',  "$attack&save=1&save_printer_config=1" ],
    [ 'GET with op=cud-save',               'GET',  "$attack&op=cud-save" ],
    [ 'GET with op=cud-forget',             'GET',  'op=cud-forget%7CCPL%7C1%7Cpc1' ],
    [ 'HEAD with op=cud-save',              'HEAD', "$attack&op=cud-save" ],
    [ 'POST with the old save=1 and no op', 'POST', "$attack&save=1&save_printer_config=1" ],
    [ 'POST with a different op',           'POST', "$attack&op=cud-delete" ],
    [ 'POST with a non-cud op',             'POST', "$attack&op=save" ],
    [ 'POST with no parameters',            'POST', q{} ],
    )
{
    my ( $name, $method, $query ) = @$case;
    my $r = run_configure( $method, $query );
    is_deeply( [ @$r{qw(stored forgotten redirected rendered)} ], [ [], [], 0, 1 ], "$name: only renders the page" );
}

my $saved = run_configure( 'POST', 'op=cud-save&auto_submit_after_drawer=1' );
is( $saved->{redirected},                          1, 'POST op=cud-save is a save' );
is( scalar @{ $saved->{stored} },                  1, 'stored once' );
is( $saved->{stored}[0]{auto_submit_after_drawer}, 1, 'with the submitted value' );

# A form that leaves the newer options out keeps the safe behaviour
is_deeply(
    [ @{ $saved->{stored}[0] }{qw(block_zero_sales drawer_button record_drawer_openings)} ],
    [ 0, 'normal', 0 ],
    'missing options: zero sales allowed, button shown, nothing recorded'
);
my $chosen = run_configure( 'POST', 'op=cud-save&block_zero_sales=1&drawer_button=hidden&record_drawer_openings=1' );
is_deeply(
    [ @{ $chosen->{stored}[0] }{qw(block_zero_sales drawer_button record_drawer_openings)} ],
    [ 1, 'hidden', 1 ],
    'chosen options are saved'
);
my $odd = run_configure( 'POST', 'op=cud-save&drawer_button=%3Cscript%3E' );
is( $odd->{stored}[0]{drawer_button}, 'normal', 'an unknown button style is not stored' );

my $types = run_configure( 'POST',
    'op=cud-save&known_payment_type=CASH&known_payment_type=CARD&known_payment_type=AC&drawer_payment_type=CASH' );
is( $types->{stored}[0]{no_drawer_payment_types}, '["CARD","AC"]', 'the unticked payment types are saved' );
ok( !exists $saved->{stored}[0]{no_drawer_payment_types}, 'left alone by a form without the list' );

my $forgot = run_configure( 'POST', 'op=cud-forget%7CCPL%7C1%7Cpc1' );
is_deeply( $forgot->{forgotten}, [ [ 'CPL', 1, 'pc1' ] ], 'POST op=cud-forget forgets that PC' );
is_deeply( $forgot->{stored},    [],                      'without saving anything else' );

my $repeated = run_configure( 'POST', 'op=cud-save&debug_mode=1&debug_mode=injected&debug_mode=value' );
is_deeply(
    [ sort keys %{ $repeated->{stored}[0] } ],
    [ sort qw(debug_mode auto_submit_after_drawer availability_timeout_ms restrict_printer_saving
            block_zero_sales drawer_button record_drawer_openings) ],
    'a repeated parameter adds no extra keys'
);

done_testing();
