import pytest

def case(slice_id: str, req: str):
    """Slice marker (BUILD-PLAN S0..S8, S9 for Station configuration and Questions, S10 for stored Files and Skills, S11 for Work Item cursors and Repositories, S12 for handoff, S13 for Floor settings (harness_settings, load_on_start), or S14 for the run record of a Work Item (wanted, actual), that must make the test pass) + the requirement it checks."""
    def deco(fn):
        return pytest.mark.req(req)(pytest.mark.slice(slice_id)(fn))
    return deco
