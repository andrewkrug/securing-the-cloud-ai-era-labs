#!/usr/bin/env python3
"""Pull the IAM and bucket policies out of a CloudFormation template, as plain JSON for IAM Access Analyzer.

Usage: python3 extract-policies.py TEMPLATE OUTDIR

Access Analyzer reads policy JSON, not CloudFormation, so this fills in what CloudFormation would:
${AWS::AccountId}, ${AWS::Region}, ${AWS::Partition}, !Ref and !GetAtt ... .Arn for buckets, roles,
functions and log groups in the same template. It writes one file per policy:
  OUTDIR/identity-<Role>.json   every inline policy of an AWS::IAM::Role, merged into one document
  OUTDIR/identity-<Policy>.json an AWS::IAM::Policy or AWS::IAM::ManagedPolicy
  OUTDIR/bucket-<Bucket>.json   the PolicyDocument of an AWS::S3::BucketPolicy
It is a lab helper, not a full CloudFormation engine: conditions, mappings and nested stacks are not resolved.
Needs PyYAML (installed with cfn-lint) and the AWS CLI for the account ID.
"""
import json
import os
import re
import subprocess
import sys

import yaml

REGION = os.environ.get("AWS_REGION") or os.environ.get("AWS_DEFAULT_REGION") or "us-west-2"


def account_id():
    try:
        return subprocess.run(
            ["aws", "sts", "get-caller-identity", "--query", "Account", "--output", "text"],
            check=True, capture_output=True, text=True).stdout.strip()
    except Exception:
        return "123456789012"


class Loader(yaml.SafeLoader):
    pass


def _tag(loader, suffix, node):
    name = "Ref" if suffix == "Ref" else "Fn::" + suffix
    if isinstance(node, yaml.ScalarNode):
        value = loader.construct_scalar(node)
        if suffix == "GetAtt":
            value = value.split(".", 1)
    elif isinstance(node, yaml.SequenceNode):
        value = loader.construct_sequence(node, deep=True)
    else:
        value = loader.construct_mapping(node, deep=True)
    return {name: value}


Loader.add_multi_constructor("!", _tag)


class Resolver:
    def __init__(self, resources, acct):
        self.res = resources
        self.pseudo = {"AWS::AccountId": acct, "AWS::Region": REGION, "AWS::Partition": "aws",
                       "AWS::URLSuffix": "amazonaws.com", "AWS::StackName": "patch-reports-lab"}

    def name_of(self, logical):
        r = self.res.get(logical, {})
        props = r.get("Properties", {})
        key = {"AWS::S3::Bucket": "BucketName", "AWS::IAM::Role": "RoleName",
               "AWS::Lambda::Function": "FunctionName", "AWS::Logs::LogGroup": "LogGroupName"}.get(r.get("Type"))
        if key and key in props:
            return self.resolve(props[key])
        return logical.lower()

    def ref(self, logical):
        if logical in self.pseudo:
            return self.pseudo[logical]
        return self.name_of(logical)

    def getatt(self, logical, attr):
        t = self.res.get(logical, {}).get("Type")
        n, a, r = self.name_of(logical), self.pseudo["AWS::AccountId"], REGION
        arns = {
            "AWS::S3::Bucket": f"arn:aws:s3:::{n}",
            "AWS::IAM::Role": f"arn:aws:iam::{a}:role/{n}",
            "AWS::Lambda::Function": f"arn:aws:lambda:{r}:{a}:function:{n}",
            "AWS::Logs::LogGroup": f"arn:aws:logs:{r}:{a}:log-group:{n}:*",
        }
        if attr == "Arn" and t in arns:
            return arns[t]
        return f"{logical}.{attr}"

    def sub(self, text, extra=None):
        def repl(m):
            key = m.group(1)
            if extra and key in extra:
                return str(self.resolve(extra[key]))
            if key in self.pseudo:
                return self.pseudo[key]
            if "." in key:
                return self.getatt(*key.split(".", 1))
            return self.ref(key)
        return re.sub(r"\$\{([^}!]+)\}", repl, text)

    def resolve(self, v):
        if isinstance(v, list):
            return [self.resolve(x) for x in v]
        if not isinstance(v, dict):
            return v
        if len(v) == 1:
            (k, x), = v.items()
            if k == "Ref":
                return self.ref(x)
            if k == "Fn::GetAtt":
                parts = x if isinstance(x, list) else x.split(".", 1)
                return self.getatt(parts[0], parts[1])
            if k == "Fn::Sub":
                return self.sub(x) if isinstance(x, str) else self.sub(x[0], x[1])
            if k == "Fn::Join":
                return x[0].join(str(self.resolve(p)) for p in x[1])
        return {k: self.resolve(x) for k, x in v.items()}


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    template, outdir = sys.argv[1], sys.argv[2]
    with open(template) as f:
        doc = yaml.load(f, Loader=Loader)
    resources = doc.get("Resources", {})
    rs = Resolver(resources, account_id())
    os.makedirs(outdir, exist_ok=True)
    written = []

    def write(name, policy):
        path = os.path.join(outdir, name)
        with open(path, "w") as f:
            json.dump(policy, f, indent=2)
        written.append(path)

    for logical, r in resources.items():
        t, props = r.get("Type"), r.get("Properties", {})
        if t == "AWS::IAM::Role" and props.get("Policies"):
            statements = []
            for p in props["Policies"]:
                st = rs.resolve(p["PolicyDocument"]).get("Statement", [])
                statements += st if isinstance(st, list) else [st]
            write(f"identity-{logical}.json", {"Version": "2012-10-17", "Statement": statements})
        elif t in ("AWS::IAM::Policy", "AWS::IAM::ManagedPolicy"):
            write(f"identity-{logical}.json", rs.resolve(props["PolicyDocument"]))
        elif t == "AWS::S3::BucketPolicy":
            bucket = props.get("Bucket", {})
            name = bucket.get("Ref", logical) if isinstance(bucket, dict) else logical
            write(f"bucket-{name}.json", rs.resolve(props["PolicyDocument"]))

    for path in written:
        print(path)


if __name__ == "__main__":
    main()
