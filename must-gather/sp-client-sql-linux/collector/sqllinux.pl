#!/usr/bin/perl
use strict;
use warnings;
use File::Copy qw(copy);
use File::Path qw(make_path);
use File::Basename qw(basename);
use Cwd qw(abs_path);
use Getopt::Long;
use FindBin;
use lib "$FindBin::Bin/../../common/modules";
use env;
use utils;

# ===============================================================
# Script Name : sqllinux.pl
# Description : Collects diagnostics for IBM Storage Protect
#               Data Protection for Microsoft SQL Server (DP4SQL)
#               on Linux:
#                 1. Configuration & control files
#                 2. Log & trace files
#                 3. System & operational diagnostics
# ===============================================================

# -----------------------------
# Parse command-line arguments
# -----------------------------
my ($output_dir, $verbose, $log_dir, $app_user);
GetOptions(
    "output-dir|o=s" => \$output_dir,
    "verbose|v"      => \$verbose,
    "log-dir=s"      => \$log_dir,
    "app-user=s"     => \$app_user,
) or die "Invalid arguments. Run with --help for usage.\n";

die "Error: --output-dir is required\n" unless $output_dir;

# -----------------------------
# Prepare output directory
# -----------------------------
$output_dir = "$output_dir/sqllinux";
make_path($output_dir) unless -d $output_dir;

# -----------------------------
# Setup
# -----------------------------
my $os = env::_os();
my %results;
my $error_log = "$output_dir/script.log";
open(my $errfh, '>', $error_log) or die "Cannot open $error_log: $!";

print "\n=== Starting DP for SQL (Linux) Must-Gather Collection ===\n" if $verbose;

# -----------------------------
# Linux only
# -----------------------------
if ($os !~ /linux/i) {
    print $errfh "Data Protection for SQL on Linux collection is supported only on Linux.\n";
    close($errfh);
    exit(0);
}

# -----------------------------
# Fixed default install paths
# -----------------------------
my $sql_dir = env::get_sql_linux_base_path() || "/opt/tivoli/tsm/client/sql/bin64";
my $api_dir = "/opt/tivoli/tsm/client/api/bin64";
my $ba_dir  = "/opt/tivoli/tsm/client/ba/bin";

print $errfh "Detected OS: $os\n";
print $errfh "DP4SQL directory: $sql_dir\n";
print $errfh "Output directory: $output_dir\n\n";
print $errfh "Warning: DP4SQL install directory not found: $sql_dir\n" unless -d $sql_dir;
print $errfh "Warning: not running as root; some files/commands may be unreadable\n" if $> != 0;

# -----------------------------
# Application user (validated, since it is used in shell commands)
# -----------------------------
$app_user ||= $ENV{SUDO_USER} || getpwuid($<) || '';
if ($app_user ne '' && $app_user !~ /^[A-Za-z0-9_][A-Za-z0-9_.-]*$/) {
    print $errfh "Warning: invalid --app-user '$app_user'; ignoring\n";
    $app_user = '';
}

# -----------------------------
# Helpers
# -----------------------------

# Record a result. Status: Success | Failed | NOT FOUND | Skipped
# (Skipped = optional item that is absent; ignored for module status)
sub set_result {
    my ($item, $status) = @_;
    $results{$item} = $status;
}

# Copy a file into $output_dir/$subdir/$dest_name
sub collect_file {
    my ($src, $subdir, $dest_name, $item, $optional) = @_;

    unless (-f $src) {
        print $errfh "Missing file: $src\n";
        set_result($item, $optional ? "Skipped" : "NOT FOUND");
        return;
    }

    make_path("$output_dir/$subdir") unless -d "$output_dir/$subdir";
    my $dest = "$output_dir/$subdir/$dest_name";

    if (copy($src, $dest)) {
        set_result($item, "Success");
        print $errfh "Collected $src\n" if $verbose;
    } else {
        set_result($item, "Failed");
        print $errfh "Copy failed for $src: $!\n";
    }
}

# True if the first word of a command is available on this system
sub have_cmd {
    my ($bin) = @_;
    return 0 unless defined $bin && $bin ne '';
    return (system("command -v \"$bin\" >/dev/null 2>&1") == 0) ? 1 : 0;
}

# Run one or more shell commands and write all output into one file.
# Each command is preceded by a "### <cmd>" header. Commands whose first
# word is not installed are skipped. Item is "NOT FOUND" (or "Skipped" when
# optional) if no command could be run.
sub run_group {
    my ($item, $subdir, $file, $optional, @cmds) = @_;

    make_path("$output_dir/$subdir") unless -d "$output_dir/$subdir";
    my $dest = "$output_dir/$subdir/$file";

    my $out;
    unless (open($out, '>', $dest)) {
        print $errfh "Cannot write $dest: $!\n";
        set_result($item, "Failed");
        return;
    }

    my $ran = 0;
    foreach my $entry (@cmds) {
        # Entry is a command string, or [binary-to-check, command] for shell builtins
        my ($bin, $cmd) = ref($entry) ? @$entry : (($entry =~ /^\s*(\S+)/)[0], $entry);
        print $out "### $cmd\n";
        if (!have_cmd($bin)) {
            print $out "(skipped: '$bin' not available)\n\n";
            next;
        }
        $ran++;
        print $errfh "Executing: $cmd\n" if $verbose;
        my $text = `$cmd 2>&1`;
        print $out (defined $text ? $text : ''), "\n";
    }
    close($out);

    if ($ran) {
        set_result($item, "Success");
    } else {
        set_result($item, $optional ? "Skipped" : "NOT FOUND");
        print $errfh "None of the commands for $item are available\n";
    }
}

# ===============================================================
# 1. Configuration & control files
# ===============================================================
print $errfh "\n=== Section 1: Configuration & Control Files ===\n";

my @config_files = (
    # [source, subdir, item, optional]
    ["$sql_dir/tdpsql.cfg",   "config/sql", "sql_tdpsql.cfg", 0],
    ["$sql_dir/dsm.sys",      "config/sql", "sql_dsm.sys",    0],
    ["$sql_dir/dsm.opt",      "config/sql", "sql_dsm.opt",    0],
    ["$api_dir/dsm.sys",      "config/api", "api_dsm.sys",    0],
    ["$api_dir/dsm.opt",      "config/api", "api_dsm.opt",    0],
    ["$ba_dir/dsm.sys",       "config/ba",  "ba_dsm.sys",     1],
    ["$ba_dir/dsm.opt",       "config/ba",  "ba_dsm.opt",     1],
    ["$ba_dir/inclexcl.txt",  "config/ba",  "ba_inclexcl.txt",1],
    ["/etc/odbcinst.ini",     "config/odbc","odbcinst.ini",   0],
    ["/etc/odbc.ini",         "config/odbc","odbc.ini",       0],
);

foreach my $cf (@config_files) {
    my ($src, $subdir, $item, $optional) = @$cf;
    collect_file($src, $subdir, basename($src), $item, $optional);
}

# ===============================================================
# 2. Log & trace files (pattern-matched search)
# ===============================================================
print $errfh "\n=== Section 2: Log & Trace Files ===\n";

# Directories to search as [output folder name, directory] (de-duplicated by real path).
# sql and api use short folder names; for the rest (undef) the name is derived from the path.
my @search_dirs = (["sql", $sql_dir], ["api", $api_dir], [undef, $ba_dir]);
push @search_dirs, [undef, $log_dir]       if $log_dir;
push @search_dirs, [undef, $ENV{DSMI_LOG}] if $ENV{DSMI_LOG};
push @search_dirs, [undef, $ENV{DSM_LOG}]  if $ENV{DSM_LOG};

if ($log_dir && !-d $log_dir) {
    print $errfh "Warning: --log-dir not found: $log_dir\n";
}

my %seen_dir;
my @log_targets;    # [tag, real path]
foreach my $sd (@search_dirs) {
    my ($tag, $dir) = @$sd;
    next unless -d $dir;
    my $real = abs_path($dir);
    next if $seen_dir{$real}++;
    unless (defined $tag) {
        ($tag = $real) =~ s{^/}{};
        $tag =~ s{[^\w.-]+}{_}g;
    }
    push @log_targets, [$tag, $real];
}
my @log_dirs = map { $_->[1] } @log_targets;

my @log_patterns = (
    qr/^dsierror.*\.log$/i,
    qr/^dsmerror.*\.log$/i,
    qr/^dsmsched.*\.log$/i,
    qr/^dsiinstr.*\.log$/i,
    qr/^dsminstr.*\.log$/i,
    qr/^dsmwebcl.*\.log$/i,
    qr/^dsmprune.*\.log$/i,
    qr/^tdpsql.*\.log$/i,
    qr/\.trc$/i,
    qr/\.out$/i,
);

my $log_count = 0;
foreach my $target (@log_targets) {
    my ($tag, $dir) = @$target;
    opendir(my $dh, $dir) or do {
        print $errfh "Cannot open directory $dir: $!\n";
        next;
    };

    foreach my $name (sort readdir($dh)) {
        my $src = "$dir/$name";
        next unless -f $src;
        next unless grep { $name =~ $_ } @log_patterns;

        make_path("$output_dir/logs/$tag") unless -d "$output_dir/logs/$tag";
        if (copy($src, "$output_dir/logs/$tag/$name")) {
            $log_count++;
            print $errfh "Collected log: $src\n" if $verbose;
        } else {
            set_result("log_$tag/$name", "Failed");
            print $errfh "Copy failed for $src: $!\n";
        }
    }
    closedir($dh);
}
set_result("log_files", $log_count ? "Success" : "NOT FOUND");
print $errfh "No log or trace files found in: @log_dirs\n" unless $log_count;

# SQL Server engine error logs
my @mssql_logs = grep { -f $_ } glob("/var/opt/mssql/log/errorlog*");
if (@mssql_logs) {
    my $ok = 1;
    make_path("$output_dir/logs/mssql");
    foreach my $f (@mssql_logs) {
        copy($f, "$output_dir/logs/mssql/" . basename($f)) or do {
            $ok = 0;
            print $errfh "Copy failed for $f: $!\n";
        };
    }
    set_result("mssql_errorlog", $ok ? "Success" : "Failed");
} else {
    print $errfh "No SQL Server errorlog files found in /var/opt/mssql/log\n";
    set_result("mssql_errorlog", "Skipped");
}

# OS security / audit log tails (/var/log/messages is collected by the system module)
my $tail_lines = 10000;
foreach my $os_log ("/var/log/secure", "/var/log/audit/audit.log") {
    my $item = basename($os_log) . "_tail";
    if (-f $os_log) {
        make_path("$output_dir/logs/os") unless -d "$output_dir/logs/os";
        my $dest = "$output_dir/logs/os/" . basename($os_log) . ".tail";
        system("tail -n $tail_lines '$os_log' > '$dest' 2>&1");
        set_result($item, (-s $dest) ? "Success" : "Failed");
    } else {
        print $errfh "Missing file: $os_log\n";
        set_result($item, "Skipped");
    }
}

# ===============================================================
# 3. System & operational diagnostics
# ===============================================================
print $errfh "\n=== Section 3: System & Operational Diagnostics ===\n";

# OS release, uname, ulimit and df -h are collected by the system module
run_group("uptime", "diagnostics", "uptime.txt", 0, "uptime");

# App user info
my @user_cmds = ("getent group tsm", ["sh", "umask"]);
unshift @user_cmds, "id $app_user", "groups $app_user" if $app_user ne '';
run_group("app_user_info", "diagnostics", "app_user_info.txt", 0, @user_cmds);

# Environment (secrets masked; mustgather passes admin credentials via env)
{
    my $env_file = "$output_dir/diagnostics/environment.txt";
    make_path("$output_dir/diagnostics") unless -d "$output_dir/diagnostics";
    if (open(my $fh, '>', $env_file)) {
        foreach my $k (sort keys %ENV) {
            my $v = ($k =~ /PASS|SECRET|TOKEN|KEY|CRED/i) ? '********' : $ENV{$k};
            print $fh "$k=$v\n";
        }
        close($fh);
        set_result("environment", "Success");
    } else {
        print $errfh "Cannot write $env_file: $!\n";
        set_result("environment", "Failed");
    }
}

# Installed packages (rpm or dpkg, whichever exists)
my $pkg_re = "TIVsm|msodbcsql|unixODBC|mssql";
run_group("installed_packages", "diagnostics", "installed_packages.txt", 0,
    "rpm -qa | grep -Ei '$pkg_re'",
    "dpkg -l | grep -Ei '$pkg_re'");

# ODBC verification
run_group("odbc_verification", "diagnostics", "odbc_verification.txt", 0,
    "odbcinst -j", "odbcinst -q -d", "odbcinst -q -s");

# Dynamic libraries
run_group("dynamic_libraries", "diagnostics", "dynamic_libraries.txt", 0,
    "ldd $sql_dir/tdpsqlc", "ls -la /opt/mssql/lib/libvdi.so*");

# Permissions audit
my $dirs_quoted = join(' ', map { "'$_'" } ($sql_dir, $api_dir, $ba_dir, @log_dirs));
run_group("permissions_audit", "diagnostics", "permissions_audit.txt", 0,
    "ls -ld $dirs_quoted", "ls -la $sql_dir/tdpsqlc");

# Mounts (df -h is collected by the system module)
run_group("mounts", "diagnostics", "mounts.txt", 0, "mount");

# Security state (SELinux / AppArmor - one or both may be absent)
run_group("security_state", "diagnostics", "security_state.txt", 0,
    "sestatus", "aa-status");

# Services & ports
run_group("services_ports", "diagnostics", "services_ports.txt", 0,
    "systemctl status mssql-server --no-pager",
    "ss -tulpn | grep -E '1433|1500'");

# ===============================================================
# Summary
# ===============================================================
if ($verbose) {
    print "\n=== DP for SQL (Linux) Must-Gather Summary ===\n";
    foreach my $k (sort keys %results) {
        printf "  %-35s : %s\n", $k, $results{$k};
    }
    print "Collected data saved in: $output_dir\n";
    print "Check script.log for failures or missing data.\n";
}

print $errfh "\n=== Collection Complete ===\n";
close($errfh);

# ===============================================================
# Exit code (0=Success, 1=Failed, 2=Partial); optional misses ignored
# ===============================================================
my @counted = grep { $results{$_} ne "Skipped" } keys %results;
my $total   = scalar @counted;
my $success = grep { $results{$_} eq "Success" } @counted;

exit(0) if $success == $total;
exit(1) if $success == 0;
exit(2);
