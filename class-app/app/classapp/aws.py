"""The one place where the app gets AWS clients.

client(service, step) returns a client for that workflow step. In the starting version every step
gets the app's one shared role (a weak spot on purpose). Set STEP_ROLE_ARNS and each step assumes its
own role instead, with no change anywhere else.
"""
import functools

import boto3
from botocore.config import Config

from .settings import settings

_config = Config(retries={"max_attempts": 5, "mode": "standard"})


@functools.lru_cache(maxsize=None)
def _session(step):
    role_arn = settings.step_role_arns.get(step)
    if not role_arn:
        return boto3.Session(region_name=settings.region)
    # Refreshing credentials for the step's own role.
    from botocore.credentials import AssumeRoleCredentialFetcher, DeferredRefreshableCredentials
    from botocore.session import get_session

    base = get_session()
    fetcher = AssumeRoleCredentialFetcher(
        client_creator=base.create_client,
        source_credentials=base.get_credentials(),
        role_arn=role_arn,
        extra_args={"RoleSessionName": f"{settings.app_name}-{step}"},
    )
    core = get_session()
    core._credentials = DeferredRefreshableCredentials(method="assume-role", refresh_using=fetcher.fetch_credentials)
    return boto3.Session(botocore_session=core, region_name=settings.region)


@functools.lru_cache(maxsize=None)
def client(service, step="app"):
    return _session(step).client(service, config=_config)


def credentials(step="app"):
    return _session(step).get_credentials().get_frozen_credentials()
