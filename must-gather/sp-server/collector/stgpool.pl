#!/usr/bin/perl
use strict;
use warnings;
use Getopt::Long;
use FindBin;
use File::Path qw(make_path);
use File::Temp qw(tempfile);
use File::Copy qw(copy);
use lib "$FindBin::Bin/../../common/modules";
use env;
use utils;

# -----------------------------
# Parameters / CLI optfile
# -----------------------------
my ($output_dir, $verbose, $optfile);
GetOptions(
    "output-dir|o=s" => \$output_dir,
    "verbose|v"      => \$verbose,
    "optfile=s"       => \$optfile,
) or die "Invalid arguments. Run with --help for usage.\n";

die "Error: --output-dir is required\n" unless $output_dir;

# SECURITY: Get credentials from ENVIRONMENT only
my $adminid  = $ENV{MUSTGATHER_ADMINID}  || '';
my $password = $ENV{MUSTGATHER_PASSWORD} || '';

die "Error: Administrator credentials are missing\n"
    unless length($adminid) && length($password);

die "Error: Credentials must not contain newline characters\n"
    if $adminid =~ /[\r\n]/ || $password =~ /[\r\n]/;

# -----------------------------
# Prepare output directory
# -----------------------------
$output_dir = "$output_dir/stgpool";
my @subdirs = qw(backup reclamation migration container);
foreach my $sub (@subdirs) {
    make_path("$output_dir/$sub") unless -d "$output_dir/$sub";
}

# -----------------------------
# Create temporary credentials file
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

# -----------------------------
# Error log
# -----------------------------
my $error_log = "$output_dir/script.log";
open(my $errfh, '>', $error_log) or die "Cannot open $error_log: $!";

# -----------------------------
# Detect BA client path
# -----------------------------
my $base_path = env::get_ba_base_path();
unless ($base_path) {
    print $errfh "BA client base path not found.\n";
    close($errfh);
    die "BA client base path not found. Exiting.\n";
}


# -----------------------------
# Locate DSMADMC binary
# -----------------------------
my $dsmadmc = "$base_path/dsmadmc";
$dsmadmc .= ".exe" if $^O =~ /MSWin32/;
unless (-x $dsmadmc) {
    print $errfh "dsmadmc not found at $dsmadmc\n";
    close($errfh);
    die "dsmadmc not found at $dsmadmc\n";
}

# -----------------------------
# DSM Option File Path
# -----------------------------
my $opt_file;
if ($optfile) {
    # User-specified option file
    $opt_file = $optfile;
} else {
    $opt_file = "$base_path/dsm.opt";
}
# -----------------------------
# Quote paths if they contain spaces
# -----------------------------
my $quoted_dsm = $dsmadmc =~ / / ? qq{"$dsmadmc"} : $dsmadmc;
my $quoted_opt = $opt_file =~ / / ? qq{"$opt_file"} : $opt_file;
my $quoted_credentials = $credentials_file =~ / /
    ? qq{"$credentials_file"}
    : $credentials_file;

# -----------------------------
# Function to run a command safely
# -----------------------------
sub run_cmd {
    my ($cmd, $outfile) = @_;
    my $full_cmd;
    if ($outfile) {
        $full_cmd = qq{$cmd > "$outfile"};
        $full_cmd .= " 2>&1" if $^O !~ /MSWin32/;
    } else {
        $full_cmd = $cmd;
    }

    print $errfh "Running: $full_cmd\n" if $verbose;

    my $status = system($full_cmd);
    $status >>= 8;
    return $status;
}

# -----------------------------
# Define dsm administrative client queries
# -----------------------------
my %static_queries = (
    "backup" => {
        "stgpool.txt" => "q stgpool f=d",
        "libv.txt"    => "q libv f=d",
    },
    "reclamation" => {
        "stgpool.txt" => "q stgpool f=d",
        "volume.txt"  => "q volume f=d",
        "libv.txt"    => "q libv f=d",
    },
    "migration" => {
        "stgpool.txt" => "q stgpool f=d",
        "volume.txt"  => "q volume f=d",
        "libv.txt"    => "q libv f=d",
    },
    "container" => {
        "container.txt" => "q container",
    },
);

# Run static queries
foreach my $category (keys %static_queries) {
    foreach my $file (keys %{ $static_queries{$category} }) {
        my $query = $static_queries{$category}{$file};
        my $outfile = "$output_dir/$category/$file";
        my $cmd = qq{$quoted_dsm -credentialsfile=$quoted_credentials -optfile=$quoted_opt "$query"};
        run_cmd($cmd, $outfile);
    }
}

# -----------------------------
# Dynamic Queries (Per Storage Pool)
# -----------------------------
my $stglist_file = "$output_dir/stgpool_list.txt";
my $select_cmd = qq{$quoted_dsm -credentialsfile=$quoted_credentials -optfile=$quoted_opt "select STGPOOL_NAME, STG_TYPE from STGPOOLS"};
run_cmd($select_cmd, $stglist_file);

open(my $sfh, '<', $stglist_file) or die "Cannot open $stglist_file: $!";
my @stgpools;
while (<$sfh>) {
    next if /^\s*$/                                  # skip blank lines
         || /ANR/                                    # skip ANR messages
         || /ANS/                                    # skip ANS messages
         || /STGPOOL_NAME/i                          # skip stgpool header
         || /-+/                                     # skip dashed lines
         || /IBM Storage Protect/i    
         || /Server/
         || /Session/                                # skip product name
         || /Command Line Administrative Interface/i # skip version info
         || /\(c\)/ 
         || /Copyright IBM Corp/i;                    # skip copyright  
    s/^\s+|\s+$//g;
    my @cols = split(/\s+/, $_, 2);
    next unless scalar @cols == 2;
    my ($name, $type) = @cols;
    push @stgpools, { name => $name, type => $type };
}
close($sfh);

# -----------------------------
# Per Storage Pool Queries
# -----------------------------
foreach my $pool (@stgpools) {
    my $name = $pool->{name};
    my $type = uc($pool->{type});
    # SHOW TRANSFERSTATS in multiple folders
    foreach my $cat (qw(backup reclamation migration)) {
        my $outfile = "$output_dir/$cat/transferstats_$name.txt";
        my $cmd = qq{$quoted_dsm -credentialsfile=$quoted_credentials -optfile=$quoted_opt "show transferstats $name"};
        run_cmd($cmd, $outfile);
    }

    # -----------------------------
    # Container-type Queries
    # -----------------------------
    if ($type eq 'CLOUD' || $type eq 'DIRECTORY') {
        my %container_queries = (
            "showsdpool_$name.txt"        => "show sdpool $name",
            "extentupdate_$name.txt"      => "q extentupdates $name",
            "damaged_extent_$name.txt"    => "q damage $name",
            "damaged_container_$name.txt" => "q damage $name type=container",
            "damaged_node_$name.txt"      => "q damage $name type=node",
        );

        foreach my $file (sort keys %container_queries) {
            my $query = $container_queries{$file};
            my $outfile = "$output_dir/container/$file";
            my $cmd = qq{$quoted_dsm -credentialsfile=$quoted_credentials -optfile=$quoted_opt "$query"};
            run_cmd($cmd, $outfile);
        }
    }
}

# -----------------------------
#  Summary Section
# -----------------------------
my %summary;

foreach my $file (keys %static_queries) {
    my $outfile = "$output_dir/$file";
    $summary{$file} = (-s $outfile) ? "Success" : "Failed";
}


if ($verbose) {
    print "\n=== Storage Pool Summary ===\n";
    foreach my $file (sort keys %summary) {
        printf "  %-40s : %s\n", $file, $summary{$file};
    }
    print "\nOutput directory: $output_dir\n";
    print "Check error.log for any failures.\n";
}

close($errfh);
