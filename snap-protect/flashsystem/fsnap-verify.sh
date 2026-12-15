#!/bin/bash
#********************************************************************************
# IBM Storage Protect
#
# (C) Copyright International Business Machines Corp. 2026
#
#--------------------------------------------------------------------------------
# ATTENTION: This is a beta-version and must not be used for production. Any 
# failure or damage on production system is under your own liabilit.
#--------------------------------------------------------------------------------
#
# Name: fsnap-verify.sh
# Desc: checks the configuration parameters and environment
#
# Dependencies:
# This scripts can run on the host where the instance is running.
# Requires jq in $jqPath 
# This script uses the Flashsystem REST API to query FlashSystem
# This script requires snapconfig.json that defines the instance specific parameters:
# - instance user name
# - FlashSystem volume groups that correspond to the instance
# - REST API server and FlashSystem credentials to authenticate with the API
#
# Usage:
# fsnap-verify.sh [-i instance-user-name | -h | --help]
#   -i instance-user-name:  Name of the instance (user) for which the snapshots are listed (optional, default is user running this command).
#   -h | --help:            Show this help message (optional).
# 
#********************************************************************************

# History
#----------
# 12/07/26 First implementation


#---------------------------------------
# global parameters
#---------------------------------------
# common functions file
#funcFile="/usr/local/bin/fsnapfunctions.sh"
funcFile="fsnapfunctions.sh"

# list of required os tools 
requiredToolsCommon="bash, sync, jq, curl, awk, ksh93, base64, mktemp, mkfifo, bc"
requiredToolsLinux="fsfreeze"
requiredToolsAix="chfs"

# list of required sudo commands:
requiredSudoCommon="mount, umount, sync, du, df"
requiredSudoLinux="fsfreeze"
requiredSudoAix="chfs"

# program version
ver=1.0

separatorWidth=0


# -----------------------------------------------------------------
# function usage 
#
# -----------------------------------------------------------------
function usage()
{
  echo
  log_info "$1"
  echo "Usage: fsnap-verify.sh [-i instance-user-name | -v -h | --help]"
  echo "  -i instance-user-name:  Name of the instance (user) for which the snapshots are listed."
  echo "                          Optional, default is user running this command."
  echo "  -h | --help:            Show this help message (optional)."
  echo
  return 0
}


# -----------------------------------------------------------------
# function check_apivolumegroup checks if volume group exists
#
# Requires 
#  $apiServer
#  $TOKEN
#  $vgName
#
# -----------------------------------------------------------------
function check_apivolumegroup()
{
  # log_debug "Entering check_apivolumegroup()"
  frc=0
  item=""

  item=$(curl -k -X POST --url "https://$apiServer/rest/v1/lsvolumegroup" \
      --header 'Content-Type: application/json' --header "X-Auth-Token: $TOKEN" \
      --data-raw '{
        "filtervalue": "name='$vgName'"
      }' 2>/dev/null | jq -r '.[] | .name')
  if [[ -z $item ]]; then 
    frc=1
  fi  

  # log_debug "check_apivolumegroup: volume group $vgName, frc=$frc"
  return $frc
}



#---------------------------------------
# Main
#---------------------------------------

### determine directory where the script is started from
basePath=$(dirname $0)
if [[ $basePath = "." ]]; then
  basePath=$PWD
fi
# echo "DEBUG: base path for $0: $basePath"

### source common functions
if [[ -f $basePath/$funcFile ]]; then
  . $basePath/$funcFile
else
  echo "ERROR: common functions file $basePath/$funcFile not found, or insufficient permission for instance user." >&2
  exit 1
fi

### present banner
log_info "program $0 version $ver started for instance $instUser (global functions version $globFuncVer)"

globalRc=0
### parse arguments from the command line
while [[ ! -z "$*" ]];
do
  case "$1" in
  "-i") # shift because we need the next arg in $1
        shift 1
        if [[ -z $1 ]]; then
          usage "Instance user name is not specified."
          exit 1
        else
          instUser=$1
        fi;;
  "-h" | "--help")
        usage "command usage"
        exit 1;;
  *)    usage "wrong argument $1"
        exit 1;;
  esac
  shift 1
done


### Check os 
log_info "Checking operating systems."
if [[ ! ($os == "Linux" || $os == "AIX") ]]; then
   log_error "Operating system $os is not supported."
   (( globalRc += 1 ))
fi
# - check SP level

### check required tools
log_info "Checking required tools. Make sure you run this check as instance user."
t=""
case "$os" in
Linux)
  requiredTools="$requiredToolsCommon, $requiredToolsLinux";;
AIX)
  requiredTools="$requiredToolsCommon, $requiredToolsAix";;
*)
  requiredTools='OS-not-suppported';;
esac
for t in $(echo $requiredTools | sed 's/,/ /g'); do
   if ! command -v $t >>/dev/null 2>&1; then
     log_error "Tool $t not found. Install the tool and make sure it is in PATH of the user."
     (( globalRc += 1 ))
   fi
done


### get the parameters for this instance user from the configFile
log_info "Parsing config file $configFile for instance user $instUser."
if ! parse_config; then
  log_error "parsing configuration parameters. Check the error messages above. "
#  (( globalRc += 1 ))
#  if there is no configuration for the user in the config file, then exit
  exit 1  
fi

### check if we found any entries in config file, if not, then exit
if (( arrLen < 0 )); then
  log_error "no configuration found for user $instUser in config file $configFile"
#  (( globalRc += 1 ))
#  if there is no configuration for the user in the config file, then exit
  exit 1  
fi


### check config parameters and apply default values where possible
log_info "Checking configuration parameters."
if ! check_config; then
  log_error "checking configuration parameters. Check the error messages above. "
  (( globalRc += 1 ))
fi


### check if $instUser exists on this server
log_info "Checking if user $instUser exists on the server."
if ! id $instUser >/dev/null 2>&1; then
  log_error "Instance user $instUser does not exist on this server. "
  (( globalRc += 1 ))
fi

### check if the SP server instance is running
log_info "Checking if Storage Protect instance for user $instUser is running."
if !  ps -u $instUser 2>/dev/null | grep -q dsmserv; then
  log_error "Storage Protect instance is not running on this server. This may be normal in a clustered environment where the instance runs on another server."
  (( globalRc += 1 ))
fi

### check if sudo is configured when not using rest api, must be done after parse-config
log_info "Checking sudo permissions for user $instUser."
t=""
case "$os" in
Linux)
  requiredSudo="$requiredSudoCommon, $requiredSudoLinux";;
AIX)
  requiredSudo="$requiredSudoCommon, $requiredSudoAix";;
*)
  requiredSudo='OS-not-suppported';;
esac
sudoCmd=${sudoCmd_Arr[0]}
if [[ ! -z $sudoCmd ]]; then
  for t in $(echo $requiredSudo | sed 's/,/ /g'); do
    if ! $sudoCmd -n -l "$t" >/dev/null 2>&1; then
      log_error "command $t is not in sudo configuration."
      (( globalRc += 1 ))
    fi
  done
else 
  log_error "Sudo command not set, due to previous configuration error."
  (( globalRc += 1 ))
fi 

### check if file systems exist
log_info "Checking if file systems exist."
i=0
while (( i <= arrLen ));
do
  fSystems=${fSystems_Arr[$i]}
  fsName=""
  for fsName in $(echo "$fSystems" | sed 's/,/ /g')
  do
    if [[ ! -d $fsName ]]; then
      log_error "File system $fsName is not mounted or does not exist."
      (( globalRc += 1 ))
    fi
  done
  (( i = i + 1 ))
done


### get the API tokens
log_info "Obtaining API tokens from FlashSystem"
i=0
while (( i <= arrLen ));
do
  apiServer=${apiServer_Arr[$i]}:${apiPort_Arr[$i]}
  apiUser=${apiUser_Arr[$i]}
  apiPw=${apiPw_Arr[$i]}
  if ! get_apitoken; then
    log_error "Unable to get API token from FlashSystem $apiServer."
    (( globalRc += 1 ))
  else
    token_Arr[$i]=$TOKEN
  fi
  (( i = i + 1 ))
    # sleep to let the API settle if there are more elements to process
  if (( i <= arrLen )); then
    sleep $multiSysSleep
  fi
done

### log the local time of each FlashSystem
i=0
while (( i <= arrLen ));
do
  apiServer=${apiServer_Arr[$i]}:${apiPort_Arr[$i]}
  TOKEN=${token_Arr[$i]}
  log_flashsystem_time
  (( i = i + 1 ))
done


### iterate through the vgsToSnap and check if volume groups exist
rc=0
i=0
log_info "Checking if volume groups exist on FlashSystems."
while (( i <= arrLen ));
do
  apiServer=${apiServer_Arr[$i]}:${apiPort_Arr[$i]}
  TOKEN=${token_Arr[$i]}
  vgsToSnap=${vgsToSnap_Arr[$i]}
  vgName=""
  for vgName in $(echo "$vgsToSnap" | sed 's/,/ /g');
  do
    # echo "  DEBUG: volume group=$vgName"
    if ! check_apivolumegroup; then
      log_error "volume group $vgName does not exist on FlashSystem $apiServer."
      (( globalRc += 1 ))
    fi 
  done
  (( i = i + 1 ))
  # sleep to let the API settle if there are more elements to process
  if (( i <= arrLen )); then
    sleep $multiSysSleep
  fi
done

print_config

log_info "-----------------------------------------------------------------------"
log_info "There are $globalRc errors in the configuration and environment."
log_info "======================================================================="

exit $globalRc
