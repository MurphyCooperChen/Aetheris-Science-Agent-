#!/usr/bin/env python3
"""LabCrew's fixed CSV/TSV profiler.

Protocol: analyze_dataset.py [csv|tsv] [max-rows]
The dataset is read from stdin and the result is written to stdout as JSON.
No input/output path is accepted, and no data or code is executed.
"""

import base64
import csv
import io
import json
import math
import statistics
import sys
from datetime import datetime, timezone

SCRIPT_VERSION = "2"
DEFAULT_MAX_ROWS = 200_000
MAX_COLUMNS = 500
MAX_CELL_CHARACTERS = 20_000
MAX_INPUT_BYTES = 64_000_000


def fail(message):
    print(json.dumps({"ok": False, "error": message}, ensure_ascii=False))
    return 2


def as_number(text):
    if text is None:
        return None
    value = text.strip()
    if not value:
        return None
    try:
        number = float(value)
    except ValueError:
        return None
    return number if math.isfinite(number) else None


def percentile(sorted_values, fraction):
    if not sorted_values:
        return None
    if len(sorted_values) == 1:
        return sorted_values[0]
    position = (len(sorted_values) - 1) * fraction
    lower = int(math.floor(position))
    upper = int(math.ceil(position))
    if lower == upper:
        return sorted_values[lower]
    weight = position - lower
    return sorted_values[lower] * (1 - weight) + sorted_values[upper] * weight


def numeric_summary(values):
    values = sorted(values)
    count = len(values)
    mean = statistics.fmean(values) if count else None
    stdev = statistics.stdev(values) if count > 1 else 0.0 if count == 1 else None
    return {
        "count": count,
        "mean": mean,
        "stdev": stdev,
        "min": values[0] if count else None,
        "p25": percentile(values, 0.25),
        "median": percentile(values, 0.5),
        "p75": percentile(values, 0.75),
        "max": values[-1] if count else None,
    }


def markdown_report(result, columns):
    lines = [
        "# 数据集分析",
        "",
        f"- 已分析行数：{result['rowCount']}{'（达到上限，已截断）' if result['truncated'] else ''}",
        f"- 列数：{result['columnCount']}",
        f"- 分隔符：`{result['delimiter']}`",
        "",
        "| 列 | 类型 | 缺失 | 数值统计 |",
        "| --- | --- | ---: | --- |",
    ]
    for column in columns:
        safe_name = column["name"].replace("|", "\\|")
        stats = column.get("statistics")
        if stats:
            detail = (
                f"n={stats['count']}, mean={stats['mean']:.6g}, "
                f"sd={stats['stdev']:.6g}, min={stats['min']:.6g}, "
                f"median={stats['median']:.6g}, max={stats['max']:.6g}"
            )
        else:
            detail = "文本列"
        lines.append(f"| {safe_name} | {column['kind']} | {column['missing']} | {detail} |")
    if result.get("chart"):
        lines += ["", "图表：`numeric-distributions.png`"]
    if result.get("chartWarning"):
        lines += ["", result["chartWarning"]]
    return "\n".join(lines) + "\n"


def make_chart(columns, numeric_values):
    try:
        import matplotlib
        matplotlib.use("Agg")
        import matplotlib.pyplot as plt

        numeric_columns = [column for column in columns if column["kind"] == "number"]
        if not numeric_columns:
            return None, None
        selected = numeric_columns[:6]
        figure, axes = plt.subplots(len(selected), 1, figsize=(8, 2.4 * len(selected)))
        if len(selected) == 1:
            axes = [axes]
        for axis, column in zip(axes, selected):
            values = numeric_values[column["index"]]
            axis.hist(values, bins=min(30, max(5, int(math.sqrt(len(values))))), color="#777777")
            axis.set_title(column["name"], fontsize=9)
            axis.tick_params(labelsize=7)
        figure.tight_layout()
        buffer = io.BytesIO()
        figure.savefig(buffer, format="png", dpi=120)
        plt.close(figure)
        return base64.b64encode(buffer.getvalue()).decode("ascii"), "numeric-distributions.png"
    except Exception as error:
        return None, f"图表未生成：{type(error).__name__}"


def main():
    if len(sys.argv) not in (1, 2, 3):
        return fail("参数数量无效")
    mode = sys.argv[1] if len(sys.argv) >= 2 else "csv"
    if mode not in ("csv", "tsv"):
        return fail("不支持的输入格式")
    try:
        max_rows = int(sys.argv[2]) if len(sys.argv) == 3 else DEFAULT_MAX_ROWS
    except ValueError:
        return fail("最大行数无效")
    max_rows = min(max(1, max_rows), DEFAULT_MAX_ROWS)

    raw = sys.stdin.buffer.read(MAX_INPUT_BYTES + 1)
    if len(raw) > MAX_INPUT_BYTES:
        return fail("数据集超过 64 MB 的执行上限")
    try:
        text = raw.decode("utf-8-sig")
    except UnicodeDecodeError:
        return fail("无法按 UTF-8 解码数据集；请先另存为 UTF-8 CSV/TSV")
    if not text.strip():
        return fail("数据集为空")

    delimiter = "\t" if mode == "tsv" else ","
    total_rows = 0
    truncated = False
    try:
        handle = io.StringIO(text, newline="")
        sample = text[:8192]
        try:
            dialect = csv.Sniffer().sniff(sample, delimiters=",\t;")
            if delimiter == "," and dialect.delimiter in (",", ";"):
                delimiter = dialect.delimiter
        except csv.Error:
            pass
        reader = csv.reader(handle, delimiter=delimiter)
        raw_headers = next(reader, None)
        if not raw_headers:
            return fail("缺少表头")
        if len(raw_headers) > MAX_COLUMNS:
            return fail("列数超过 500，已停止分析")
        headers = []
        seen = {}
        for index, name in enumerate(raw_headers):
            base = (name.strip() or f"column_{index + 1}")[:160]
            seen[base] = seen.get(base, 0) + 1
            headers.append(base if seen[base] == 1 else f"{base}_{seen[base]}")

        missing = [0] * len(headers)
        numeric_values = [[] for _ in headers]
        non_numeric = [0] * len(headers)
        examples = [[] for _ in headers]

        for row in reader:
            if total_rows >= max_rows:
                truncated = True
                break
            total_rows += 1
            if len(row) < len(headers):
                row += [""] * (len(headers) - len(row))
            for index in range(len(headers)):
                cell = row[index][:MAX_CELL_CHARACTERS]
                if not cell.strip():
                    missing[index] += 1
                    continue
                number = as_number(cell)
                if number is None:
                    non_numeric[index] += 1
                    if len(examples[index]) < 3:
                        examples[index].append(cell[:160])
                elif len(numeric_values[index]) < max_rows:
                    numeric_values[index].append(number)
    except csv.Error as error:
        return fail(f"CSV 解析失败：{error}")

    columns = []
    for index, name in enumerate(headers):
        numeric_count = len(numeric_values[index])
        is_numeric = numeric_count > 0 and numeric_count >= non_numeric[index]
        column = {
            "name": name,
            "index": index,
            "missing": missing[index],
            "nonNumeric": non_numeric[index],
            "kind": "number" if is_numeric else "text",
            "examples": examples[index],
        }
        if is_numeric:
            column["statistics"] = numeric_summary(numeric_values[index])
        columns.append(column)

    result = {
        "ok": True,
        "scriptVersion": SCRIPT_VERSION,
        "generatedAt": datetime.now(timezone.utc).isoformat(),
        "rowCount": total_rows,
        "columnCount": len(headers),
        "truncated": truncated,
        "delimiter": delimiter,
        "columns": columns,
        "chart": None,
    }
    chart_png, chart_note = make_chart(columns, numeric_values)
    if chart_png:
        result["chart"] = "numeric-distributions.png"
    if chart_note:
        result["chartWarning"] = chart_note

    response = {
        "ok": True,
        "rowCount": total_rows,
        "columnCount": len(headers),
        "truncated": truncated,
        "analysis": result,
        "markdown": markdown_report(result, columns),
        "chartPNG": chart_png,
    }
    print(json.dumps(response, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
