"""Stand-in for the ecdsa package in the Checkov environment.

Checkov imports ecdsa at every start, but only uses it to check the signature of external rule
packages. This repository has none. The real package has an unpatched flaw (CVE-2024-23342), so it
is left out. If a signature ever has to be checked, this file stops the scan instead of accepting it.
"""
import sys
import types


class BadSignatureError(Exception):
    pass


class UnexpectedDER(Exception):
    pass


class MalformedPointError(Exception):
    pass


class NIST256p:
    order = 0


def _refuse(*_args, **_kwargs):
    raise RuntimeError("signed external checks need the real ecdsa package, see ci/ecdsa_compat.py")


class VerifyingKey:
    from_pem = from_der = from_string = staticmethod(_refuse)


def _module(name, **content):
    module = types.ModuleType("ecdsa." + name)
    module.__dict__.update(content)
    sys.modules[module.__name__] = module
    return module


der = _module("der", UnexpectedDER=UnexpectedDER)
errors = _module("errors", MalformedPointError=MalformedPointError)
util = _module("util", sigdecode_der=_refuse)
