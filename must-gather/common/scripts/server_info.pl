#!/usr/bin/perl
use strict;
use warnings;
use Getopt::Long;
use FindBin;
use File::Path qw(make_path);
use File::Temp qw(tempfile);
use lib "$FindBin::Bin/../modules";
use env;
use utils;

# -----------------------------
# Parameters
# -----------------------------
my ($output_dir, $verbose, $optfile);
GetOptions(
    "output-dir|o=s" => \$output_dir,
    "verbose|v"      => \$verbose,
    "optfile=s"      => \$optfile,
) or die "Invalid arguments.\n";

die "Error: --output-dir is required\n" unless $output_dir;

# -----------------------------
# Credentials (ENV only)
# -----------------------------
my $adminid  = $ENV{MUSTGATHER_ADMINID}  || '';
my $password = $ENV{MUSTGATHER_PASSWORD} || '';

# -----------------------------
# Prepare output directory
# -----------------------------
$output_dir = "$output_dir/server";
make_path($output_dir) unless -d $output_dir;

# -----------------------------
# Logging
# -----------------------------
my $error_log = "$output_dir/script.log";
open(my $errfh, '>', $error_log) or die "Cannot open $error_log: $!";

# -----------------------------
# Validate credentials
# -----------------------------
my $server_failed = 0;
my $failure_reason = '';

unless ($adminid) {
    print $errfh "MUSTGATHER_ADMINID is required\n";
    $server_failed = 1;
    $failure_reason = "Missing AdminID";
}

unless ($password) {
    print $errfh "MUSTGATHER_PASSWORD is required\n";
    $server_failed = 1;
    $failure_reason = "Missing Password";
}

if ($adminid =~ /[\r\n]/ || $password =~ /[\r\n]/) {
    print $errfh "Credentials must not contain newline characters\n";
    $server_failed = 1;
    $failure_reason = "Invalid credentials";
}

# -----------------------------
my $credentials_file;

# Automatically delete credentials file when script exits
END {
    if (defined $credentials_file && -e $credentials_file) {
        unlink($credentials_file)
            or warn "WARNING: Unable to delete credentials file: $!";
    }
}

sub create_credentials_file {
    my ($directory, $adminid, $password) = @_;

    my ($fh, $filename) = tempfile(
        'mustgather_credentials_XXXXXX',
        DIR    => $directory,
        UNLINK => 0
    );

    # Restrict file permissions
    if ($^O =~ /MSWin32/i) {
        my $username = $ENV{USERNAME};
        my $domain   = $ENV{USERDOMAIN};

        die "Unable to determine Windows username\n"
            unless defined $username && length $username;

        my $principal = defined $domain && length $domain
            ? "$domain\\$username"
            : $username;

        # Suppress icacls output using cmd.exe redirection
        my $icacls_cmd = qq{icacls "$filename" /inheritance:r /grant:r "$principal:(F)" >NUL 2>&1};

        my $status = system('cmd.exe', '/c', $icacls_cmd);

        die "Unable to restrict credentials file permissions\n"
            if $status != 0;

    } else {
        chmod(0600, $filename)
            or die "Unable to restrict credentials file permissions: $!";
    }

    # Credentials file format:
    # First line: Administrator ID
    # Second line: Password
    print {$fh} "$adminid\n$password\n"
        or die "Unable to write credentials file: $!";

    close($fh)
        or die "Unable to close credentials file: $!";

    return $filename;
}

unless ($server_failed) {
    $credentials_file = create_credentials_file(
        $output_dir,
        $adminid,
        $password
    );

    # Clear credentials from variables and environment
    undef $adminid;
    undef $password;

    delete $ENV{MUSTGATHER_ADMINID};
    delete $ENV{MUSTGATHER_PASSWORD};
}

# -----------------------------
# Detect BA base path
# -----------------------------
my $base_path = env::get_ba_base_path();
unless ($base_path) {
    print $errfh "BA client base path not found.\n";
    $server_failed = 1;
    $failure_reason = "BA base path not found";
}

# -----------------------------
# Determine opt file
# -----------------------------
my $opt_file = $optfile ? $optfile : "$base_path/dsm.opt";

# -----------------------------
# Locate dsmadmc
# -----------------------------
my $os = $^O;
my $dsmadmc;

if ($os =~ /MSWin32/i) {
    $dsmadmc = `where dsmadmc.exe 2>nul`;
    chomp($dsmadmc);
    $dsmadmc ||= "$base_path\\dsmadmc.exe";
} else {
    $dsmadmc = `which dsmadmc 2>/dev/null`;
    chomp($dsmadmc);
    $dsmadmc ||= "$base_path/dsmadmc";
}

unless ($dsmadmc && -e $dsmadmc) {
    print $errfh "dsmadmc not found.\n";
    $server_failed = 1;
    $failure_reason = "dsmadmc not found";
}

my $quoted_dsm = $dsmadmc =~ / / ? qq{"$dsmadmc"} : $dsmadmc;
my $quoted_opt = $opt_file =~ / / ? qq{"$opt_file"} : $opt_file;
my $quoted_credentials = defined $credentials_file && $credentials_file =~ / /
    ? qq{"$credentials_file"}
    : $credentials_file;

# -----------------------------
# Safe command runner (mask password)
# -----------------------------
sub run_cmd {
    my ($cmd, $outfile) = @_;

    my $full_cmd = qq{$cmd > "$outfile" 2>&1};

    # Mask password in logs
    my $log_cmd = $full_cmd;
    $log_cmd =~ s/-password=\S+/-password=********/i;

    print $errfh "Executing: $log_cmd\n" if $verbose;

    my $status = system($full_cmd);
    $status >>= 8;

    return $status;
}

# -----------------------------
# Connectivity Test
# -----------------------------
unless ($server_failed) {

    my $connect_file = "$output_dir/connect_test.txt";
    my $connect_cmd = qq{$quoted_dsm -credentialsfile=$quoted_credentials -optfile=$quoted_opt "q status"};

    my $status = run_cmd($connect_cmd, $connect_file);

    if ($status != 0 || !-s $connect_file) {
        $server_failed = 1;
        $failure_reason = "Connectivity Failed";
    }
    else {
        open(my $fh, '<', $connect_file);
        while (<$fh>) {
            if (/ANS1025E|Authentication failure/i) {
                $server_failed = 1;
                $failure_reason = "Authentication Failed";
                last;
            }
        }
        close($fh);
    }
}

# -----------------------------
# Queries
# -----------------------------
my %server_queries = (
    "system.txt"    => "query system",
    "nodes.txt"     => "q node f=d",
    "occupancy.txt" => "q occ",
    "schedules.txt" => "q schedule f=d",
    "events.txt"    => "q event * * begindate=-7 enddate=-0",
    "backup_copygroups.txt"  => "q copygroup * * * standard type=backup f=d",
    "archive_copygroups.txt" => "q copygroup * * * standard type=archive f=d",
);

unless ($server_failed) {

    foreach my $file (sort keys %server_queries) {
        my $query = $server_queries{$file};
        my $outfile = "$output_dir/$file";
        my $cmd = qq{$quoted_dsm -credentialsfile=$quoted_credentials -optfile=$quoted_opt "$query"};
        run_cmd($cmd, $outfile);
    }

    my $actoutfile = "$output_dir/actlog.txt";
    my $act_cmd = qq{$quoted_dsm -comma -credentialsfile=$quoted_credentials -optfile=$quoted_opt "query actlog begindate=today-7"};
    run_cmd($act_cmd, $actoutfile);
}

close($errfh);

# -----------------------------
# Summary
# -----------------------------
my %summary;

foreach my $file (sort keys %server_queries) {

    if ($server_failed) {
        $summary{$file} = "Failed ($failure_reason)";
    }
    else {
        my $outfile = "$output_dir/$file";
        $summary{$file} = (-s $outfile) ? "Success" : "Failed";
    }
}

if ($verbose) {
    print "\n=== Server Module Summary ===\n";
    foreach my $file (sort keys %summary) {
        printf "  %-30s : %s\n", $file, $summary{$file};
    }
    print "Collected server info saved in: $output_dir\n";
}

# -----------------------------
# Exit Code
# -----------------------------
my $Success_count = 0;
my $fail_count = 0;
my $total = scalar keys %summary;

foreach my $status (values %summary) {
    $Success_count++ if $status =~ /^Success/;
    $fail_count++    if $status =~ /^Failed/;
}

my $module_status;
if ($Success_count == $total) {
    $module_status = "Success";
} elsif ($fail_count == $total) {
    $module_status = "Failed";
} else {
    $module_status = "Partial";
}

exit($module_status eq "Success" ? 0 : $module_status eq "Partial" ? 2 : 1);