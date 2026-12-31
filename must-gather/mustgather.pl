#!/usr/bin/perl
use strict;
use warnings;
use Getopt::Long;
use File::Path qw(make_path remove_tree);
use FindBin;
use lib "$FindBin::Bin/common/modules";  
use utils;
use File::Spec;

# ----------------------------------
# Parameters
# ----------------------------------
# Command-line optfile for must-gather execution
my ($product, $output_dir, $time, $optfile, $modules, $no_compress, $verbose, $help, $adminid, $caseno, $log_dir, $app_user);

GetOptions(
    "product|p=s"     => \$product,      # Product name to collect
    "output-dir|o=s"  => \$output_dir,   # Base output directory
    "optfile=s"       => \$optfile,      # Path to optfile file
    "modules|m=s"     => \$modules,      # Comma-separated module list
    "no-compress"     => \$no_compress,  # Skip compression of results
    "verbose|v"       => \$verbose,      # Verbose mode
    "help|h"          => \$help,         # Show help
    "adminid|id=s"    => \$adminid,      # Server admin ID
    "caseno|c=s"      => \$caseno,       # IBM Support Case Number
    "log-dir=s"       => \$log_dir,      # Extra log directory (sp-client-sql-linux)
    "app-user=s"      => \$app_user,     # Application OS user (sp-client-sql-linux)
) or die("Error in command line arguments\n");

my $password;
# Mandatory arguments check
if ($help) {
    print_usage();
    exit 0;
}else{
    die "Error: --product is mandatory\n" unless $product;
    die "Error: --output-dir is mandatory\n" unless $output_dir;
    die "Error: --caseno is mandatory\n" unless $caseno;
    die "Error: --adminid is mandatory\n" unless $adminid;

    # Validate case number format and sanitize
    $caseno = utils::validate_caseno($caseno);

    # ----------------------------------
    # Validate product name
    # ----------------------------------
    my %valid_products = (
        'sp-client-ba'       => 1,
        'sp-server'          => 1,
        'sp-client-vmware'   => 1,
        'sp-client-hyperv'   => 1,
        'sp-client-sql'      => 1,
        'sp-client-oracle'   => 1, 
        'sp-client-exchange' => 1, 
        'sp-client-domino'   => 1, 
        'sp-client-sap-hana'   => 1,
        'sp-client-sap-oracle' =>1,  
        'sp-client-sap-db2'   => 1,
        'sp-client-hsm'   => 1,
        'sp-client-sql-linux' => 1,
    );

    unless (exists $valid_products{$product}) {
        die "Error: Invalid product '$product'.\nRun with --help to see supported products.\n";
    }

    # SECURITY: Interactive password prompt ONLY if adminid provided

 if ($adminid) {

    my $read_ok = 0;
    # -----------------------------
    # Try Term::ReadKey (works on Windows + Unix)
    # -----------------------------
    eval {
        require Term::ReadKey;
        Term::ReadKey->import();

        print "\nEnter password for admin '$adminid': ";
        Term::ReadKey::ReadMode('noecho');

        $password = <STDIN>;

        Term::ReadKey::ReadMode('restore');
        print "\n";

        die "Failed to read password\n" unless defined $password;

        chomp $password;
        $read_ok = 1;
    };

    # -----------------------------
    # Try Term::ReadPassword
    # -----------------------------
    if (!$read_ok) {
        eval {
            require Term::ReadPassword;
            Term::ReadPassword->import();

            print "\nEnter password for admin '$adminid': ";
            $password = Term::ReadPassword::read_password();
            print "\n";

            chomp $password;
            $read_ok = 1;
        };
    }

    # -----------------------------
    # Unix fallback using stty
    # -----------------------------
    if (!$read_ok && $^O !~ /MSWin32/i) {

        print "Enter password for admin '$adminid': ";

        system("stty", "-echo");
        $password = <STDIN>;
        system("stty", "echo");

        print "\n";
        chomp $password;

        $read_ok = 1;
    }

    # -----------------------------
    # Final fallback (visible input)
    # -----------------------------
    if (!$read_ok) {

        warn "WARNING: Secure password masking not available. Input will be visible.\n";

        print "Enter password for admin '$adminid': ";
        $password = <STDIN>;

        chomp $password;
        $read_ok = 1;
    }

    die "Failed to read password\n" unless $read_ok;
}
# Generate timestamp for unique output folder
my $timestamp = utils::timestamp();

# ----------------------------------
# Cleanup previous must-gather output
# ----------------------------------
sub cleanup {
    my ($output_dir, $verbose) = @_;

    # Validate input
    unless (defined $output_dir && length $output_dir) { 
        warn "Cleanup skipped: invalid output directory\n";
        return;
    }

    # Absolute safety checks
    if ($output_dir eq '/' ||
        $output_dir =~ /^C:\\?$/i ||
        $output_dir =~ /^[A-Za-z]:\\?$/) {
        warn "Refusing to clean unsafe directory: $output_dir\n";
        return;
    }

    # Skip if directory does not exist
    unless (-d $output_dir) {
        print "Cleanup skipped: $output_dir does not exist\n" if $verbose;
        return;
    }

    opendir(my $dh, $output_dir) or do {
        warn "Cannot open directory $output_dir: $!\n";
        return;
    };

    while (my $entry = readdir($dh)) {
        next if $entry =~ /^\.\.?$/;

        # Only remove mustgather folders
        next unless $entry =~ /^mustgather_/i;

        my $full_path = File::Spec->catdir($output_dir, $entry);

        print "Removing previous folder: $full_path\n" if $verbose;

        remove_tree($full_path, { error => \my $err });

        if (@$err) {
            warn "Errors removing $full_path:\n";
            for my $diag (@$err) {
                my ($file, $message) = %$diag;
                warn "$file: $message\n";
            }
        }
    }

    closedir($dh);
}
# Clean previous must-gather folders
cleanup($output_dir);

# Create fresh output folder for this run
$output_dir = File::Spec->catdir($output_dir, "mustgather_${caseno}_${product}_$timestamp");
make_path($output_dir) unless -d $output_dir;

}
# ----------------------------------
# Print help if requested
# ----------------------------------


# Verbose log
print "Starting must-gather for product: $product\n" if $verbose;

# ----------------------------------
# Map product to its must-gather script
# ----------------------------------
 my %product_scripts = (
        'sp-client-ba' => "$FindBin::Bin/sp-client-ba/mustgather.pl",
        'sp-server' => "$FindBin::Bin/sp-server/mustgather.pl",
        'sp-server-sta' => "$FindBin::Bin/sp-server-sta/mustgather.pl",
        'sp-client-hyperv' => "$FindBin::Bin/sp-client-hyperv/mustgather.pl",
        'sp-client-sql' => "$FindBin::Bin/sp-client-sql/mustgather.pl",
        'sp-client-oracle' => "$FindBin::Bin/sp-client-oracle/mustgather.pl",
        'sp-client-sap-hana' => "$FindBin::Bin/sp-client-sap-hana/mustgather.pl",
        'sp-client-domino' => "$FindBin::Bin/sp-client-domino/mustgather.pl",
        'sp-client-exchange' => "$FindBin::Bin/sp-client-exchange/mustgather.pl",
        'sp-client-vmware' => "$FindBin::Bin/sp-client-vmware/mustgather.pl",
        'sp-client-sap-oracle'=> "$FindBin::Bin/sp-client-sap-oracle/mustgather.pl",
        'sp-client-sap-db2'=> "$FindBin::Bin/sp-client-sap-db2/mustgather.pl",
        'sp-client-hsm' => "$FindBin::Bin/sp-client-hsm/mustgather.pl",
        'sp-client-sql-linux' => "$FindBin::Bin/sp-client-sql-linux/mustgather.pl",
        # Add more products as developed
    );

# Execute corresponding product script with provided parameters
if (exists $product_scripts{$product}) {

     # SECURITY: Set credentials in environment ONLY during execution
        local %ENV = (%ENV, 
            MUSTGATHER_ADMINID => $adminid || '',
            MUSTGATHER_PASSWORD => $password || ''
        );

    my $script = $product_scripts{$product};
    my @cmd = ("perl", $script, "-o", $output_dir);
    push @cmd, ("--product", $product) if $product;
    push @cmd, ("-m", $modules)       if $modules;
    push @cmd, "--no-compress"        if $no_compress;
    push @cmd, "-v"                   if $verbose;
    push @cmd, ("--optfile", $optfile) if $optfile;
    push @cmd, ("--log-dir", $log_dir) if $log_dir;
    push @cmd, ("--app-user", $app_user) if $app_user;
    


    system(@cmd) == 0 or die "Failed to execute $script\n";

     # CRITICAL: IMMEDIATE cleanup after child exits
        delete $ENV{MUSTGATHER_ADMINID};
        delete $ENV{MUSTGATHER_PASSWORD};
}

# SECURITY: Zero memory before compression
$password = undef if defined $password;
$adminid = undef if defined $adminid;


# SECURITY: Zero memory before compression
$password = undef if defined $password;
$adminid = undef if defined $adminid;


# SECURITY: Zero memory before compression
$password = undef if defined $password;
$adminid = undef if defined $adminid;


# ----------------------------------
# Usage helper
# ----------------------------------
sub print_usage {
    print <<"USAGE";
Usage: mustgather.pl --product <name> --output-dir <path> --caseno <case_number> --adminid <admin_id> [options]

Mandatory:
  --product, -p      Product name (sp-client-ba, sp-client-vmware, sp-client-sql, sp-server, sp-client-hyperv, sp-client-oracle, sp-client-exchange, sp-client-domino, sp-client-sap-hana , sp-client-sap-oracle, sp-client-sap-db2, sp-client-hsm, sp-client-sql-linux)
  --output-dir, -o   Target folder for collected data
  --caseno, -c       IBM Support Case Number (format: TS followed by 9 digits, e.g., TS020757841)
  --adminid, -id     Storage Protect server admin ID (password prompted securely)
  
Optional:
  --modules, -m      Comma-separated modules (default: all)
   \x1b[33mNote : For sp-client-ba, there is no need to provide the --module parameter; it collects all by default.\x1b[0m
  --optfile          Path to optfile file (default if not provided)
  --log-dir          Extra log directory to search (sp-client-sql-linux only)
  --app-user         OS user running DP4SQL, for id/groups output (sp-client-sql-linux only)
  --no-compress      Disable compression
  --verbose, -v      Verbose logging
  --help, -h         Show this help
USAGE
}

# ----------------------------------
# Compress output folder if not disabled
# ----------------------------------
if (!$no_compress) {

    my $zip_name = "$output_dir.zip";
    my $compress_success = 0;
    if ($^O =~ /MSWin32/i) {
        # Windows compression using PowerShell
        my $ps_cmd = "powershell -Command \"Compress-Archive -Path '$output_dir\\*' -DestinationPath '$zip_name' -Force\"";
        $compress_success = (system($ps_cmd) == 0);
    } else {
        # Unix-like compression using zip
        $compress_success = (system("zip -r '$zip_name' '$output_dir' >/dev/null 2>&1") == 0);
    }

    # Double-check zip file actually exists
    if ($compress_success && -f $zip_name) {


        # Remove uncompressed folder ONLY if compression succeeded
        remove_tree($output_dir, {error => \my $err});
        if (@$err) {
            warn "Errors occurred while removing $output_dir:\n";
            for my $diag (@$err) {
                my ($file, $message) = %$diag;
                warn "$file: $message\n";
            }
        }

    } else {
        warn "Compression failed. Original folder preserved: $output_dir\n";
    }
}

 print "This file can be sent to IBM Support team for analysis.\n\n";