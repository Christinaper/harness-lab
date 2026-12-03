import glob, json, sys

path = sys.argv[1] if len(sys.argv) > 1 else sorted(glob.glob("logs/run-*.jsonl"))[-1]
ev = [json.loads(l) for l in open(path, encoding="utf-8")]
t = ev[0]
print("日志:", path)
print("条件: 说明文字=%s 描述写上限=%s 固定命令=%s" % (t.get("notice"), t.get("limit_in_desc"), bool(t.get("only_cmd"))))
nums = lambda s: [int(x) for x in s.split("\n") if x.strip().isdigit()]
for e in ev:
    if e["event"] == "tool_call":
        print("命令:", "允许" if e["approved"] else "拒绝", e["command"][:90])
    elif e["event"] == "tool_result":
        out, sent = e["output"], e["sent_to_model_chars"]
        if sent < len(out):
            half = t["max_output"] // 2
            head = out[:half].split("\n")[:-1]    # 丢掉可能被切断的最后一行
            tail = out[-half:].split("\n")[1:]    # 丢掉可能被切断的第一行
            seen, full = nums("\n".join(head + tail)), nums(out)
            print(f"  输出 {len(out)} 字符,模型看到 {sent} 字符;完整数字 {len(full)} 个,模型完整看到 {len(seen)} 个")
            print(f"  完整输出的最大值 = {max(full)};模型看到的部分的最大值 = {max(seen)}")
        else:
            print(f"  输出 {len(out)} 字符(未截断): {out[:80]!r}")
    elif e["event"] == "assistant" and not e["tool_calls"]:
        print("最终回答:", e["content"][:300].replace("\n", " "))
