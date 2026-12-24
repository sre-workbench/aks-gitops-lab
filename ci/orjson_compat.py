"""Stand-in for orjson in the Checkov environment, based on Python's own json module.

policy_sentry, a dependency of Checkov, only calls orjson.loads() on its bundled data file.
Anything else fails with a clear AttributeError. Remove this file once orjson has a fixed release.
"""
import json

loads = json.loads
JSONDecodeError = json.JSONDecodeError
