# shellcheck shell=bash
# AWS EC2 provider (on-demand instances with local NVMe). Interface: see lib/provider-cherry.sh.
# Meant as the LAST RESORT (STANDBY_LAST_PROVIDERS): it is dearer than bare metal, and AWS also bills
# outbound traffic per GB, which is NOT part of the price `ods stock` shows.
# Differences from the bare-metal providers:
#  - AWS publishes no stock. aws_stock lists types the region offers and the account's vCPU quota
#    allows; only the create call shows whether there is capacity (it tries every zone).
#  - Calls are regional, so a server id here is "REGION:i-0123...".
#  - The instance only sees its private address (1:1 NAT). ods passes the public one to
#    standby-init.sh (--public-ip).
# The svi secret holds one line, ACCESS_KEY_ID:SECRET_ACCESS_KEY, of an IAM user that has only
# config/aws-iam-policy.json. Requests are signed by curl (--aws-sigv4, curl >= 7.75).

AWS_API_VERSION=2016-11-15
AWS_VCPU_QUOTA=L-1216C47A      # "Running On-Demand Standard (A, C, D, H, I, M, R, T, Z) instances"

# credentials go to curl as a config file through a pipe, never on its command line (visible in /proc)
aws_curl(){ local service=$1 region=$2 key; shift 2
  [ -s "$AWS_KEY_FILE" ] || { echo "aws: access key sealed (svi unseal $AWS_SECRET)" >&2; return 1; }
  key=$(tr -d '\n\r ' <"$AWS_KEY_FILE")
  [[ "$key" =~ ^[A-Z0-9]{16,128}:[A-Za-z0-9/+=]{30,128}$ ]] || { echo "aws: the secret $AWS_SECRET must be one line ACCESS_KEY_ID:SECRET_ACCESS_KEY" >&2; return 1; }
  curl -s -m 60 --aws-sigv4 "aws:amz:$region:$service" -K <(printf 'user = "%s"\n' "$key") "$@"; }
# REGION ACTION [Param=value...] -> XML
aws_ec2(){ local region=$1 action=$2 a=() x; shift 2
  [[ "$region" =~ ^[a-z]{2}(-[a-z]+)+-[0-9]+$ ]] || { echo "aws: bad region '$region'" >&2; return 1; }
  for x in "$@"; do a+=(--data-urlencode "$x"); done
  aws_curl ec2 "$region" "https://ec2.$region.amazonaws.com/" --data-urlencode "Action=$action" --data-urlencode "Version=$AWS_API_VERSION" "${a[@]}"; }
# Run python code $1 on the XML reply on stdin. Available: r (root, namespaces stripped), err (AWS error
# code or ""), msg, t(element, path) = text or "". No valid XML: exit 3.
aws_xml(){ local code=$1; shift; python3 -I -c 'import sys,datetime
import xml.etree.ElementTree as E
try: r=E.fromstring(sys.stdin.read())
except E.ParseError: sys.exit(3)
for e in r.iter(): e.tag=e.tag.split("}")[-1]
t=lambda e,p: (e.findtext(p) or "").strip()
err=t(r,".//Error/Code"); msg=t(r,".//Error/Message")
'"$code" "$@"; }

aws_enabled(){ [ -s "$AWS_KEY_FILE" ] || svi is-sealed "$AWS_SECRET"; }
aws_unlocked(){ [ -s "$AWS_KEY_FILE" ]; }
aws_secret(){ echo "$AWS_SECRET"; }
aws_token_file(){ echo "$AWS_KEY_FILE"; }

# Linux on-demand USD/h from the price list API (served from us-east-1 for every region)
aws_price(){
  local f='{"Type":"TERM_MATCH","Field":"%s","Value":"%s"}' filters
  # shellcheck disable=SC2059
  filters=$(printf "$f,$f,$f,$f,$f,$f" instanceType "$1" regionCode "$2" operatingSystem Linux tenancy Shared preInstalledSw NA capacitystatus Used)
  aws_curl pricing us-east-1 https://api.pricing.us-east-1.amazonaws.com/ -H 'Content-Type: application/x-amz-json-1.1' \
    -H 'X-Amz-Target: AWSPriceListService.GetProducts' -d "{\"ServiceCode\":\"AmazonEC2\",\"Filters\":[$filters]}" | python3 -I -c 'import json,sys
d=json.load(sys.stdin)
if "PriceList" not in d: sys.exit("aws: no price: %s" % (d.get("message") or d.get("Message") or d.get("__type")))
p=[float(x["pricePerUnit"]["USD"]) for i in d["PriceList"] for o in json.loads(i)["terms"].get("OnDemand",{}).values() for x in o["priceDimensions"].values()]
p=[x for x in p if x>0]
if p: print(max(p))'; }

# vCPUs the account may run in this region; empty = unknown (then the create call decides)
aws_quota(){
  aws_curl servicequotas "$1" "https://servicequotas.$1.amazonaws.com/" -H 'Content-Type: application/x-amz-json-1.1' \
    -H 'X-Amz-Target: ServiceQuotasV20190624.GetServiceQuota' -d "{\"ServiceCode\":\"ec2\",\"QuotaCode\":\"$AWS_VCPU_QUOTA\"}" | python3 -I -c 'import json,sys
try: print(int(json.load(sys.stdin)["Quota"]["Value"]))
except (ValueError,KeyError,TypeError): pass'; }

# one candidate row; every step is a remote call, so aws_stock runs the rows in parallel
aws_stock_row(){ local plan=$1 region=$2 out vcpu nvme quota price
  out=$(aws_ec2 "$region" DescribeInstanceTypes "InstanceType.1=$plan" | aws_xml '
if err: sys.exit("aws %s %s: %s %s" % (sys.argv[1],sys.argv[2],err,msg))
for i in r.findall("instanceTypeSet/item"): print(t(i,"vCpuInfo/defaultVCpus") or 0, t(i,"instanceStorageInfo/totalSizeInGB") or 0)' "$plan" "$region") || return
  read -r vcpu nvme <<<"$out"
  [ -n "$nvme" ] || { echo "aws: $plan is not offered in $region" >&2; return; }
  [ "$nvme" -gt 0 ] || { echo "aws: $plan has no local NVMe (network disks only), skipped" >&2; return; }
  quota=$(aws_quota "$region")
  if [ -n "$quota" ] && [ "$quota" -lt "$vcpu" ]; then
    echo "aws: $plan needs $vcpu vCPUs, the quota in $region is $quota: request an increase of 'Running On-Demand Standard instances' ($AWS_VCPU_QUOTA)" >&2; return; fi
  price=$(aws_price "$plan" "$region")
  [ -n "$price" ] || { echo "aws: no price for $plan in $region, skipped (the price cap cannot be checked)" >&2; return; }
  awk -v p="$plan" -v r="$region" -v u="$price" -v f="$USD_TO_EUR" 'BEGIN{printf "aws %s %s %.3f\n",p,r,u*f}'; }
aws_stock(){  # reads candidate rows "aws plan region" from stdin
  local plan region
  while read -r _ plan region; do
    aws_unlocked || { echo "aws: access key sealed, $plan $region not checked" >&2; continue; }
    aws_stock_row "$plan" "$region" </dev/null &
  done; wait
}

# newest official Ubuntu server image (owner = Canonical) for a release, e.g. 24.04
aws_image(){ aws_ec2 "$1" DescribeImages Owner.1=099720109477 Filter.1.Name=name "Filter.1.Value.1=ubuntu/images/hvm-ssd*/ubuntu-*-$2-amd64-server-*" \
    Filter.2.Name=state Filter.2.Value.1=available Filter.3.Name=architecture Filter.3.Value.1=x86_64 | aws_xml '
if err: sys.exit("aws: images: %s %s" % (err,msg))
l=sorted((t(i,"creationDate"),t(i,"imageId"),t(i,"rootDeviceName")) for i in r.findall("imagesSet/item"))
if l: print(l[-1][1], l[-1][2])'; }

# security group of this validator's standbys in VPC $2 (created on first use); prints its id. SSH only
# from this primary. The validator ports are open: the standby's own nftables rules do the filtering.
aws_secgroup(){ local region=$1 vpc=$2 name=$ODS_OWNER_TAG id src rule e
  id=$(aws_ec2 "$region" DescribeSecurityGroups Filter.1.Name=group-name "Filter.1.Value.1=$name" Filter.2.Name=vpc-id "Filter.2.Value.1=$vpc" \
    | aws_xml 'print(t(r,"securityGroupInfo/item/groupId"))') || return 1
  if [ -z "$id" ]; then
    id=$(aws_ec2 "$region" CreateSecurityGroup "GroupName=$name" "GroupDescription=ods standby" "VpcId=$vpc" \
      TagSpecification.1.ResourceType=security-group TagSpecification.1.Tag.1.Key=role TagSpecification.1.Tag.1.Value=ods \
      TagSpecification.1.Tag.2.Key=owner "TagSpecification.1.Tag.2.Value=$ODS_OWNER_TAG" | aws_xml '
if err: sys.exit("aws: security group: %s %s" % (err,msg))
print(t(r,"groupId"))') || return 1
  fi
  [ -n "$id" ] || return 1
  local rules=("udp 0 65535 0.0.0.0/0" "tcp 1024 65535 0.0.0.0/0" "icmp -1 -1 0.0.0.0/0")
  for src in "$(primary_ip)" ${STANDBY_EXTRA_SSH_SOURCES//,/ }; do [[ "$src" == */* ]] || src=$src/32; rules+=("tcp 22 22 $src"); done
  for rule in "${rules[@]}"; do
    local proto from to cidr; read -r proto from to cidr <<<"$rule"
    e=$(aws_ec2 "$region" AuthorizeSecurityGroupIngress "GroupId=$id" "IpPermissions.1.IpProtocol=$proto" "IpPermissions.1.FromPort=$from" \
      "IpPermissions.1.ToPort=$to" "IpPermissions.1.IpRanges.1.CidrIp=$cidr" | aws_xml 'print((err+" "+msg).strip())') || return 1
    case "$e" in ""|InvalidPermission.Duplicate*) ;; *) echo "aws: security group rule $rule: $e" >&2; return 1 ;; esac
  done
  echo "$id"; }

aws_create(){
  local plan=$1 region=$2 host=$3 zones subnets rel image rootdev ud az subnet vpc sg out e id
  zones=$(aws_ec2 "$region" DescribeInstanceTypeOfferings LocationType=availability-zone Filter.1.Name=instance-type "Filter.1.Value.1=$plan" \
    | aws_xml '
if err: sys.exit("aws %s: %s %s" % (sys.argv[1],err,msg))
print(" ".join(t(i,"location") for i in r.findall("instanceTypeOfferingSet/item")))' "$region") || { say "aws: cannot query $region (see above)"; return; }
  subnets=$(aws_ec2 "$region" DescribeSubnets Filter.1.Name=default-for-az Filter.1.Value.1=true | aws_xml '
z=sys.argv[1].split()
for i in r.findall("subnetSet/item"):
    if t(i,"availabilityZone") in z: print(t(i,"availabilityZone"),t(i,"subnetId"),t(i,"vpcId"))' "$zones")
  [ -n "$subnets" ] || { say "aws: no default subnet in $region in a zone that has $plan (zones: ${zones:-none}); a default VPC is needed: aws ec2 create-default-vpc"; return; }
  for rel in $AWS_UBUNTU_RELEASES; do read -r image rootdev <<<"$(aws_image "$region" "$rel")"; [ -n "$image" ] && break; done
  [ -n "$image" ] || { say "aws: no Ubuntu image found in $region (tried: $AWS_UBUNTU_RELEASES)"; return; }
  # Ubuntu's images refuse root logins by default; ods works as root, with its key only
  ud=$(printf '#cloud-config\ndisable_root: false\nssh_pwauth: false\nssh_authorized_keys:\n  - %s\n' "$(cat "$SSH_KEY_PUB")" | base64 -w0)
  while read -r az subnet vpc <&4; do
    sg=$(aws_secgroup "$region" "$vpc" </dev/null) || { say "aws: cannot prepare the security group in $region"; return; }
    out=$(aws_ec2 "$region" RunInstances MinCount=1 MaxCount=1 "InstanceType=$plan" "ImageId=$image" "UserData=$ud" \
      InstanceInitiatedShutdownBehavior=terminate MetadataOptions.HttpTokens=required \
      NetworkInterface.1.DeviceIndex=0 "NetworkInterface.1.SubnetId=$subnet" "NetworkInterface.1.SecurityGroupId.1=$sg" NetworkInterface.1.AssociatePublicIpAddress=true \
      "BlockDeviceMapping.1.DeviceName=$rootdev" "BlockDeviceMapping.1.Ebs.VolumeSize=$AWS_ROOT_GB" BlockDeviceMapping.1.Ebs.VolumeType=gp3 BlockDeviceMapping.1.Ebs.DeleteOnTermination=true \
      TagSpecification.1.ResourceType=instance TagSpecification.1.Tag.1.Key=role TagSpecification.1.Tag.1.Value=ods \
      TagSpecification.1.Tag.2.Key=owner "TagSpecification.1.Tag.2.Value=$ODS_OWNER_TAG" TagSpecification.1.Tag.3.Key=Name "TagSpecification.1.Tag.3.Value=$host" </dev/null \
      | aws_xml 'print(err or "ok", msg if err else t(r,"instancesSet/item/instanceId"))')
    read -r e id <<<"$out"
    if [ "$e" = ok ] && [[ "$id" =~ ^i-[0-9a-f]+$ ]]; then
      # a new id can be unknown to the next API call for a few seconds: "not found" would mean "gone"
      for _ in $(seq 1 30); do [ "$(aws_state "$region:$id" </dev/null)" != gone ] && break; sleep 2; done
      echo "$region:$id"; return; fi
    say "aws create in $az failed: ${out:-no valid answer}"
    case "$e" in InsufficientInstanceCapacity|Unsupported) ;; *) return ;; esac     # only these depend on the zone
  done 4<<<"$subnets"
}

aws_state(){
  aws_ec2 "${1%%:*}" DescribeInstances "InstanceId.1=${1#*:}" | aws_xml '
if err: print("gone" if err=="InvalidInstanceID.NotFound" else "wait"); sys.exit()
i=r.find("reservationSet/item/instancesSet/item")
if i is None: print("wait"); sys.exit()
s=t(i,"instanceState/name"); ip=t(i,"ipAddress")
print("gone" if s in ("terminated","shutting-down") else "ready "+ip if s=="running" and ip else "wait")' || echo wait
}

aws_destroy(){ aws_ec2 "${1%%:*}" TerminateInstances "InstanceId.1=${1#*:}" | aws_xml 'print(err or 200,end="")'; }

# every region of the candidates files (a region taken out of them is no longer watched)
aws_regions(){ { awk '$1=="aws"{print $3}' "$CANDIDATES_FILE" /etc/ods/candidates.conf /etc/ods/candidates-agave.conf 2>/dev/null
  [ "$(state_get provider)" = aws ] && state_get region; } | sort -u; }
aws_list_region(){ aws_ec2 "$1" DescribeInstances Filter.1.Name=tag:role Filter.1.Value.1=ods Filter.2.Name=tag:owner "Filter.2.Value.1=$ODS_OWNER_TAG" \
    Filter.3.Name=instance-state-name Filter.3.Value.1=pending Filter.3.Value.2=running Filter.3.Value.3=stopping Filter.3.Value.4=stopped </dev/null | aws_xml '
if err: sys.exit("aws %s: %s %s" % (sys.argv[1],err,msg))
for i in r.findall("reservationSet/item/instancesSet/item"):
    c=datetime.datetime.fromisoformat(t(i,"launchTime").replace("Z","+00:00"))
    print("aws", sys.argv[1]+":"+t(i,"instanceId"), t(i,"ipAddress") or "-", int(c.timestamp()))' "$1"; }
# fails if any region could not be read: an unseen standby must not look like "none"
aws_list_tagged(){ local region pid rc=0 pids=()
  for region in $(aws_regions); do aws_list_region "$region" & pids+=($!); done
  for pid in "${pids[@]}"; do wait "$pid" || rc=1; done; return $rc; }
