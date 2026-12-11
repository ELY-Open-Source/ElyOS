# The bar's layout check, shared by the bar and weather tests: needs monitor(), TOKENS, FRAME, BAR_HEIGHT and GAP.

# The bar's items left to right with their screen rects, without the ones not shown: an empty tray, the more item while nothing folds, DND while off.
def bar_items(state):
    hidden = {"tray"} if state["tray"] == [] or not any(not item["folded"] for item in state["tray"]) else set()
    hidden |= set() if state["folding"] else {"more"}
    hidden |= set() if state["status"]["dnd"] else {"dnd"}
    return [(name, state["rects"][name]) for name in ["ai", "workspaces", "title", "tray", "more", "weather", "status", "clock", "session"] if name not in hidden]

# Each item inside the bar and centred on its height, the left group and the right group each GAP apart, the title clear of the right group.
def check_bar(state):
    width = monitor()["width"] / monitor()["scale"]
    items = bar_items(state)
    for name, rect in items + [(name, state["rects"][name]) for name in ["network", "volume"]]:
        assert rect["x"] >= FRAME and rect["x"] + rect["width"] <= width - FRAME and rect["y"] >= 0 and rect["y"] + rect["height"] <= BAR_HEIGHT, (name, rect)
        assert abs(rect["y"] + rect["height"] / 2 - BAR_HEIGHT / 2) <= 0.5, (name, rect)
    names = [name for name, _ in items]
    assert names[:3] == ["ai", "workspaces", "title"] and names[-4:] == ["weather", "status", "clock", "session"], names
    for (left, a), (right, b) in zip(items, items[1:]):
        between = b["x"] - (a["x"] + a["width"])
        if left == "tray" and right == "more":
            assert abs(between - TOKENS["space"]["sm"]) <= 0.5, (left, a, right, b)
        elif left == "title":
            assert between >= GAP - 0.5, (left, a, right, b)
        else:
            assert abs(between - GAP) <= 0.5, (left, a, right, b)
