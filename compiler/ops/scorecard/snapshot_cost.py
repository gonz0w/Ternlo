"""Compare verified worker sessions against fixed compiler snapshots."""
import fresh_cost as cost
import resident_profile as profile
import score
from score import require

REVISIONS = {"baseline": "3b0c4768cce3e4a536c3d93768b5277107d8f1bd",
             "candidate": "7e7f9c2ed7bcc9400608f786de37914f6451cd66"}
MODES = {"baseline": "worker-session", "candidate": "snapshot-session"}


def command(arm, project, source, out):
    return [project / "bin/ternlo-fast", MODES[arm], "--out", out, source]


def report(data):
    require(data["modes"] == MODES, "wrong compiler lifetime")
    return cost.report(data, REVISIONS)


def campaign(tmp, timed):
    data = cost.compare(tmp, timed, REVISIONS, command)
    if timed:
        data["modes"] = MODES
        report(data)
        return data


if __name__ == "__main__":
    profile.main(campaign, report, "snapshot.json", __doc__)
