package AAPP::Loop::Vendor;

use strict;
use warnings;
use utf8;
use v5.26;

use AAPP::Loop::Vendor::Antigravity ();
use AAPP::Loop::Vendor::Claude      ();

my %VENDORS = (
    antigravity => 'AAPP::Loop::Vendor::Antigravity',
    claude      => 'AAPP::Loop::Vendor::Claude',
);

# Usage     : my $class = AAPP::Loop::Vendor::get('antigravity')
# Purpose   : Returns the vendor adapter class for the given vendor name.
# Returns   : Package name string, or undef for an unknown vendor.
sub get
{
    my ($name) = @_;
    return if !defined $name;
    return $VENDORS{ lc($name) };
}

# Usage     : my @names = AAPP::Loop::Vendor::names()
# Purpose   : Returns the supported vendor names in sorted order.
# Returns   : List of vendor name strings.
sub names
{
    return sort keys %VENDORS;
}

# Usage     : my $bool = AAPP::Loop::Vendor::is_account_error($text)
# Purpose   : Detects signed-out, quota-exhausted or refused-model messages in CLI output.
# Returns   : 1 if it is an account problem, 0 otherwise.
sub is_account_error
{
    my ($text) = @_;
    return 0 if !defined $text || $text eq '';
    return 1 if $text =~ /\b(?:not logged in|signed out|unauthenticated|unauthorized|invalid api key|authentication required|quota exceeded|rate limit exceeded|usage limit|credit balance|model not found|model .* not available|unsupported model)\b/i;
    return 0;
}

1;
