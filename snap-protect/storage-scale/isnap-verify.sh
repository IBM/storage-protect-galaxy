#!/bin/bash
#********************************************************************************
# IBM Storage Protect
#
# (C) Copyright International Business Machines Corp. 2026
#                                                                              
# Name: isnap-verify.sh
# Desc: prints and verifies isnap configuration, including
#  - command line parameter
#  - presents of globale function file
#  - operating system (Linux or AIX)
#  - required tools defined in $requiredTools
#  - configuration file
#  - required sudo configuration defined in $requiredSudo
#  - presents of file systems and filesets 
#
# Input: 
# -i instance-name: name of the instance user, default is the user running this script
#
# Dependencies:
# this scripts runs on the host where the instance is running and uses sudo
# requires isnapconfig.json that is parsed in isnapfunctions.sh
#
# Usage:
# isnap-verify.sh [-i instance-user-name | --help]
#   -i instance-user-name:  Name of the instance (user) for which the snapshots are listed (optional, default is user running this command).
#   -h | --help:            Show this help message (optional).
# 
#********************************************************************************
#
# History
# 11/25/26 first implementation
# 12/07/26 added check if $instUser exists and SP instance is running -version 1.1
# 12/07/26 if there is no configuration for the user in $configFile, then exit

#---------------------------------------
# global parameters
#---------------------------------------
# common functions file name
funcFile="isnapfunctions.sh"

# list of required os tools 
requiredTools="bash, jq, curl, awk, bc"

# list of required sudo commands:
requiredSudo="mmcrsnapshot,mmlssnapshot,mmdelsnapshot,mmrestorefs,mmsysmonc,mmlsfileset,du"

# version of the program
ver="1.1"


#------------------------------------------------------------------
# Print usage
#------------------------------------------------------------------
function usage()
{
    if [[ ! -z $1 ]]; then
     echo "ERROR: $1"
    fi

    echo "Usage:"
    echo "isnap-verify.sh [-i instance-user-name | --help]"
    echo " -i instance-user-name:  Name of the instance (user) for which the snapshots are listed (optional, default is user running this command)."
    echo " -h | --help:            Show this help message (optional)."
    echo
    return 0
}


#---------------------------------------
# Main
#---------------------------------------

### determine directory where the script is started from and source the function file
# this will set the $instUser (may be overwritten with parameter -i)
basePath=$(dirname $0)
if [[ $basePath = "." ]]; then
  basePath=$PWD
fi
#echo "DEBUG: base path for $0: $basePath"

### source common functions
if [[ -a $basePath/$funcFile ]]; then
  . $basePath/$funcFile
else
  echo "  ERROR: common functions in file $funcFile not found in $PWD."
  exit 1 
fi

### present banner
echo -e "\n============================================================================================="
echo -e "INFO: $(date) program $0 version $ver started by $instUser (global function $globFuncVer)"

globalRc=0
### parse arguments from the command line
while [[ ! -z "$*" ]];
do
  case "$1" in
  "-i") shift 1
        if [[ -z $1 ]]; then 
		      usage "Instance user name is not specified."
		      exit 1
		    else
		      instUser=$1
	 	    fi;;
  "-h" | "--help")
        usage
        exit 1;;
  *)    usage "wrong argument $1"
        exit 1;;
  esac
  shift 1
done

### Check prerequisites
# check os level
echo -e "\nINFO: Checking operating systems."
if [[ ! ($os == "Linux" || $os == "AIX") ]]; then
   echo "  ERROR: Operating system $os is not supported."
   (( globalRc += 1 ))
fi
# - check SP level

# check tools
echo -e "\nINFO: Checking required tools. Make sure you run this check as instance user."
t=""
for t in $(echo $requiredTools | sed 's/,/ /g'); do
   if ! command -v $t >>/dev/null 2>&1; then
     echo "  ERROR: Tool $t not found. Install the tool and make sure it is in PATH of the user."
     (( globalRc += 1 ))
   fi
done

### get the parameters for this instance user from the config_file
echo -e "\nINFO: Parsing configuration parameters from config file $configFile for instance user $instUser."
if ! parse_config; then
  echo -e "  ERROR: parsing configuration parameters. Check the error messages above. "
#  (( globalRc += 1 ))
#  if there is no configuration for the user in the config file, then exit
  exit 1  
fi

### check config parameters and apply default values where possible
echo -e "\nINFO: Checking configuration parameters."
if ! check_config; then
  echo "  ERROR: checking configuration parameters. Check the error messages above. "
  (( globalRc += 1 ))
fi

### check if $instUser exists on this server
echo -e "\nINFO: Checking if instance user $instUser exists."
if ! id $instUser >/dev/null 2>&1; then
  echo "  ERROR: Instance user $instUser does not exist on this server. "
  (( globalRc += 1 ))
fi

### check if the SP server instance is running
echo -e "\nINFO: Checking if Storage Protect instance for user $instUser is running."
if !  ps -u $instUser 2>/dev/null | grep -q dsmserv; then
  echo "  ERROR: Storage Protect instance is not running on this server. "
  echo "         This may be normal in a clustered environment where the instance runs on another server."
  (( globalRc += 1 ))
fi

### check if sudo is configured when not using rest api, must be done after parse-config
if [[ -z $apiServer ]]; then
  echo -e "\nINFO: Checking sudo permissions for user $instUser."
  t=""
  for t in $(echo $requiredSudo | sed 's/,/ /g'); do
    if ! $sudoCmd -n -l "$t" >/dev/null 2>&1; then
      echo "  ERROR: command $t is not in sudo configuration."
      (( globalRc += 1 ))
    fi
  done
fi


# iterate through the dirsToSnap and check file system and filesets
frc=0
echo -e "\nINFO: Checking if configured file systems and filesets exist."
for item in $(echo "$dirsToSnap" | sed 's/,/ /g'); do
  fsName=$(echo $item | cut -d'+' -f 1)
  fsetName=$(echo $item | cut -d'+' -f 2 -s)
  if [[ -z $fsetName ]]; then
    fsetName=root
  fi
  fsetPath=""
  if [[ -z $apiServer ]]; then 
    fsetPath=$($gpfsPath/mmlsfileset $fsName $fsetName 2>>/dev/null | grep -w "$fsetName" | awk '{print $3}') 
  else 
	  fsetPath=$(curl -k -X GET --header 'Accept: application/json' --header "Authorization: Basic $apiCredential" "https://$apiServer/scalemgmt/v2/filesystems/$fsName/filesets/$fsetName" 2>>/dev/null | jq ".filesets[] | .config.path" 2>>/dev/null | sed 's/\"//g')
  fi 
  if [[ -z $fsetPath || $fsetPath == "null" ]]; then
    echo "  ERROR: fileset $fsetName does not exist on file system $fsName."
     (( globalRc += 1 ))
  fi
done 


print_config


echo -e "\n--------------------------------------------------------------------------------------------------------"
echo "INFO: $globalRc errors found during check."
echo -e "========================================================================================================\n"
exit $globalRc

