#!/usr/bin/env python3
"""Generate a research deck from the JSON path supplied as argv[1]."""
import json
import re
import sys
from pathlib import Path

from pptx import Presentation
from pptx.util import Inches, Pt
from pptx.dml.color import RGBColor
from pptx.enum.text import PP_ALIGN
from PIL import Image

FONT = "PingFang SC"
INK = RGBColor(23, 32, 51)
MUTED = RGBColor(100, 116, 139)
ACCENT = RGBColor(15, 118, 110)
SOFT = RGBColor(244, 248, 247)


def clean_markdown(text):
    text = re.sub(r"!\[([^\]]*)\]\([^)]*\)", r"\1", text or "")
    text = re.sub(r"\[([^\]]+)\]\(([^)]+)\)", r"\1（\2）", text)
    text = text.replace("**", "").replace("`", "")
    text = re.sub(r"^#{1,6}\s*", "", text, flags=re.MULTILINE)
    text = re.sub(r"^\s*(?:[-*+]|\d+[.)])\s+", "", text, flags=re.MULTILINE)
    text = re.sub(r"^\s*>\s?", "", text, flags=re.MULTILINE)
    return text.strip()


def lines_from(text, limit=12):
    cleaned = clean_markdown(text)
    result = []
    in_code = False
    for raw in cleaned.splitlines():
        line = raw.strip()
        if line.startswith("```"):
            in_code = not in_code
            continue
        if in_code or not line or re.fullmatch(r"[\s|:\-]+", line):
            continue
        if line.startswith("|") and line.endswith("|"):
            line = line.strip("|").replace("|", " · ")
        result.append(line)
        if len(result) >= limit:
            break
    return result


def extract_section(text, keywords):
    source = (text or "").splitlines()
    for index, line in enumerate(source):
        match = re.match(r"^(#{1,6})\s+(.+)$", line.strip())
        if not match:
            continue
        heading = match.group(2).lower()
        if any(keyword in heading for keyword in keywords):
            level = len(match.group(1))
            collected = []
            for following in source[index + 1:]:
                next_heading = re.match(r"^(#{1,6})\s+", following.strip())
                if next_heading and len(next_heading.group(1)) <= level:
                    break
                collected.append(following)
            return "\n".join(collected)
    return ""


def set_title(slide, text, subtitle=None):
    box = slide.shapes.add_textbox(Inches(0.65), Inches(0.42), Inches(12.0), Inches(0.85))
    frame = box.text_frame
    frame.clear()
    paragraph = frame.paragraphs[0]
    paragraph.text = text
    paragraph.font.name = FONT
    paragraph.font.size = Pt(30)
    paragraph.font.bold = True
    paragraph.font.color.rgb = INK
    if subtitle:
        caption = slide.shapes.add_textbox(Inches(0.68), Inches(1.18), Inches(11.8), Inches(0.35))
        p = caption.text_frame.paragraphs[0]
        p.text = subtitle
        p.font.name = FONT
        p.font.size = Pt(12)
        p.font.color.rgb = MUTED


def add_bullets(slide, items, left, top, width, height, size=19):
    box = slide.shapes.add_textbox(left, top, width, height)
    frame = box.text_frame
    frame.clear()
    frame.word_wrap = True
    for index, item in enumerate(items):
        paragraph = frame.paragraphs[0] if index == 0 else frame.add_paragraph()
        paragraph.text = str(item)
        paragraph.font.name = FONT
        paragraph.font.size = Pt(size)
        paragraph.font.color.rgb = INK
        paragraph.space_after = Pt(10)
        paragraph.level = 0


def add_note(slide, text):
    slide.notes_slide.notes_text_frame.text = text


def add_figure(slide, path):
    max_width = Inches(10.8)
    max_height = Inches(4.85)
    with Image.open(path) as image:
        width, height = image.size
    ratio = width / max(height, 1)
    box_ratio = max_width / max_height
    if ratio > box_ratio:
        picture_width = max_width
        picture_height = int(max_width / ratio)
    else:
        picture_height = max_height
        picture_width = int(max_height * ratio)
    left = int((13.333 * 914400 - picture_width) / 2)
    top = Inches(1.55) + int((max_height - picture_height) / 2)
    slide.shapes.add_picture(str(path), left, top, width=picture_width, height=picture_height)


def main():
    if len(sys.argv) != 3:
        raise SystemExit("usage: export_slides.py deck.json output.pptx")
    deck_path = Path(sys.argv[1]).resolve()
    output_path = Path(sys.argv[2]).resolve()
    with deck_path.open("r", encoding="utf-8") as handle:
        data = json.load(handle)

    prs = Presentation()
    prs.slide_width = Inches(13.333)
    prs.slide_height = Inches(7.5)
    blank = prs.slide_layouts[6]

    slide = prs.slides.add_slide(blank)
    set_title(slide, data.get("title", "研究报告"))
    accent = slide.shapes.add_shape(1, Inches(0.7), Inches(1.55), Inches(1.2), Inches(0.08))
    accent.fill.solid()
    accent.fill.fore_color.rgb = ACCENT
    accent.line.fill.background()
    add_bullets(slide, ["摘要 · 关键指标 · 研究图表 · 参考文献与限制"], Inches(0.72), Inches(2.1), Inches(11.5), Inches(2.0), 24)
    add_note(slide, "来源说明：标题来自 deck.json；完整摘要、证据与参考文献见随附研究报告。")

    slide = prs.slides.add_slide(blank)
    set_title(slide, "摘要", "研究问题、方法与主要结论的概览")
    abstract = clean_markdown(data.get("abstract", "")) or "摘要内容见研究报告。"
    if len(abstract) > 1100:
        abstract = abstract[:1100] + "……（完整摘要见报告）"
    add_bullets(slide, [abstract], Inches(0.72), Inches(1.55), Inches(11.9), Inches(5.3), 21)
    add_note(slide, "来源说明：本页文字来自 deck.json 的 abstract 字段，仅做截断和 Markdown 符号清理。")

    slide = prs.slides.add_slide(blank)
    set_title(slide, "关键指标与结论", "数字与结论均应结合报告中的证据和上下文理解")
    metrics = data.get("keyMetrics", [])[:5]
    metric_lines = [f"{item.get('name', '指标')}：{item.get('value', '')}" for item in metrics]
    conclusion_text = extract_section(data.get("markdownBody", ""), ["结论", "结果", "发现", "conclusion", "results"])
    conclusions = lines_from(conclusion_text or data.get("markdownBody", ""), limit=5)
    conclusions = [item[:220] for item in conclusions[:4]] or ["详细结论与论证见研究报告。"]
    if metric_lines:
        add_bullets(slide, metric_lines, Inches(0.72), Inches(1.6), Inches(3.65), Inches(4.9), 20)
        add_bullets(slide, conclusions, Inches(4.65), Inches(1.6), Inches(7.95), Inches(5.1), 18)
    else:
        add_bullets(slide, conclusions, Inches(0.72), Inches(1.6), Inches(11.8), Inches(5.1), 20)
    add_note(slide, "来源说明：指标来自 deck.json 的 keyMetrics；结论提取自 markdownBody 的结论/结果章节或正文，未生成新的事实。")

    figures = data.get("figures", [])
    for index, figure in enumerate(figures[:3]):
        image_path = deck_path.parent / figure.get("path", "")
        if not image_path.is_file():
            continue
        slide = prs.slides.add_slide(blank)
        set_title(slide, f"研究图表 {index + 1}", "原始图片与完整图注见报告及 web/assets")
        try:
            add_figure(slide, image_path)
        except Exception as error:
            add_bullets(slide, [f"图表无法嵌入：{error}"], Inches(0.8), Inches(2.0), Inches(11.5), Inches(2.0), 18)
        add_note(slide, f"来源说明：图片来自 deck.json figures 第 {index + 1} 项，文件为 Mission 图表的本地副本；数据与制图上下文见研究报告。")

    slide = prs.slides.add_slide(blank)
    set_title(slide, "参考文献与限制", "可追溯来源与适用边界")
    references = lines_from(data.get("referencesMarkdown", ""), limit=8)
    references = [item[:190] for item in references] or ["完整参考文献见 report/report.md 与 report/report.html。"]
    limitation_text = extract_section(data.get("markdownBody", ""), ["限制", "局限", "不足", "limitation"])
    limitations = lines_from(limitation_text, limit=5)
    if not limitations:
        limitations = ["本页仅摘录限制章节；单来源、待核实及推断性结论需结合证据矩阵审慎使用。"]
    add_bullets(slide, references, Inches(0.72), Inches(1.58), Inches(7.35), Inches(5.35), 14)
    add_bullets(slide, limitations, Inches(8.35), Inches(1.58), Inches(4.25), Inches(5.2), 15)
    add_note(slide, "来源说明：参考资料来自 referencesMarkdown；限制来自 markdownBody 的限制/局限章节。未核验条目的证据状态以报告证据矩阵为准。")

    prs.core_properties.title = data.get("title", "研究报告")
    prs.core_properties.subject = "Mission research delivery"
    output_path.parent.mkdir(parents=True, exist_ok=True)
    prs.save(str(output_path))
    print(f"saved {len(prs.slides)} slides to {output_path}")


if __name__ == "__main__":
    main()