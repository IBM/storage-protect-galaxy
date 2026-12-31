#  Must-Gather Scripts for IBM Storage Protect for Databases - SQL (Linux)
# sp-client-sql-linux
## Overview
These scripts collect system, network, configuration, logs, server and performance data, plus Data Protection for Microsoft SQL Server (DP4SQL) specific data, on Linux.

## Tested Platforms
- Linux

## Prerequisites
- Perl 5.x installed
- IBM Storage Protect Data Protection for SQL must be installed in `/opt/tivoli/tsm/client/sql/bin64`.
- Run as root (or with sudo) so all config, log and audit files are readable.
- Output directory must have write permissions
- The Backup-Archive client is optional. If it is not installed, the `config`, `performance` and `server` modules are skipped.

## How to Run
### Basic Command
```bash
perl mustgather.pl --product sp-client-sql-linux --output-dir <target_path> --caseno <caseno> --adminid <adminid> --verbose
```

## Mandatory Parameters

- `--product, -p` : Product name (`sp-client-sql-linux`)
- `--output-dir, -o` : Target folder for collected data
- `--caseno, -c` : IBM Support Case Number (format: TS followed by 9 digits, e.g., TS020757841)
- `--adminid, -id` : Storage Protect server admin ID (password will be prompted securely)

## Optional Parameters

- `--modules, -m` : Comma-separated list of modules to collect (default: all)
- `--log-dir` : Extra directory to search for logs/traces (e.g. `/var/log/tsm`)
- `--app-user` : OS user that runs DP4SQL, used for `id` / `groups` output (default: `$SUDO_USER` or current user)
- `--optfile` : Path to storage protect options file
- `--no-compress` : Disable output compression
- `--verbose, -v` : Print detailed logs
- `--help, -h` : Display usage

## Example
```bash
sudo perl mustgather.pl --product sp-client-sql-linux --output-dir /tmp/mustgather_output --adminid admin --caseno TS738982982 --log-dir /var/log/tsm --app-user mssql --verbose
```

## Data Collection Modules

- `system`, `network`, `server`, `config`, `performance` : Common modules, same as `sp-client-ba`.

- `sqllinux` : Collects DP4SQL data on Linux (output folder `sqllinux/`), described below.

### 1. Configuration & control files (`sqllinux/config/`)

| File | Description |
|------|-------------|
| `/opt/tivoli/tsm/client/sql/bin64/tdpsql.cfg` | DP4SQL agent configuration |
| `/opt/tivoli/tsm/client/sql/bin64/dsm.sys`, `dsm.opt` | SQL client TSM options |
| `/opt/tivoli/tsm/client/api/bin64/dsm.sys`, `dsm.opt` | Storage Protect API options |
| `/opt/tivoli/tsm/client/ba/bin/dsm.sys`, `dsm.opt`, `inclexcl.txt` | Backup-Archive client files (if present) |
| `/etc/odbcinst.ini`, `/etc/odbc.ini` | System ODBC drivers and DSNs |

### 2. Log & trace files (`sqllinux/logs/`)

Searched in: `sql/bin64`, `api/bin64`, `ba/bin`, `--log-dir`, `$DSMI_LOG`, `$DSM_LOG`. Matching files are copied to `logs/sql/` and `logs/api/` for the SQL and API directories. Other directories get a folder named after their path. If two entries resolve to the same directory, it is collected once.

Patterns: `dsierror*.log`, `dsmerror*.log`, `dsmsched*.log`, `dsiinstr*.log`, `dsminstr*.log`, `dsmwebcl*.log`, `dsmprune*.log`, `tdpsql*.log`, `*.trc`, `*.out`.

Also collected: `/var/opt/mssql/log/errorlog*`, and the last 10000 lines of `/var/log/secure` and `/var/log/audit/audit.log`.

`/var/log/messages` is not collected here; the `system` module already collects it (`system/messages.log`).

### 3. System & operational diagnostics (`sqllinux/diagnostics/`)

| Output file | Commands |
|-------------|----------|
| `uptime.txt` | `uptime` |
| `app_user_info.txt` | `id`, `groups`, `getent group tsm`, `umask` |
| `environment.txt` | `env` (values of names containing PASS/SECRET/TOKEN/KEY/CRED are masked) |
| `installed_packages.txt` | `rpm -qa` / `dpkg -l` filtered for TIVsm, msodbcsql, unixODBC, mssql |
| `odbc_verification.txt` | `odbcinst -j`, `-q -d`, `-q -s` |
| `dynamic_libraries.txt` | `ldd tdpsqlc`, `ls -la /opt/mssql/lib/libvdi.so*` |
| `permissions_audit.txt` | `ls -ld` on search dirs, `ls -la tdpsqlc` |
| `mounts.txt` | `mount` |
| `security_state.txt` | `sestatus`, `aa-status` |
| `services_ports.txt` | `systemctl status mssql-server`, `ss -tulpn` filtered for 1433/1500 |

The following are already collected by the `system` module and are not repeated: `/etc/os-release`, `uname -a`, `ulimit -a`, `df -h` and `/var/log/messages`.

Commands that are not installed on the host are noted in the output file and skipped. Optional items that are absent (BA client files, OS logs, SQL Server errorlog) do not make the module `Partial`.

Check `script.log` inside the `sqllinux` folder for details on any missing data.
