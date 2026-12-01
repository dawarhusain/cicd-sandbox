from dt_common import banner


def test_banner():
    assert banner("dev") == "[dev] dt_common v1"
