#!/usr/bin/env python3
"""Compute a small, fixed RDKit descriptor set for one SMILES string.

Protocol: molecular_descriptors.py. The SMILES is read as UTF-8 stdin data,
never as Python code, a shell expression or a file path. The JSON result is
written to stdout; this script performs no network or filesystem writes.
"""

import json
import sys
from datetime import datetime, timezone

SCRIPT_VERSION = "2"
MAX_SMILES_CHARACTERS = 4_096


def fail(message, code=2):
    print(json.dumps({"ok": False, "error": message}, ensure_ascii=False))
    return code


def main():
    if len(sys.argv) != 1:
        return fail("参数数量无效")
    raw = sys.stdin.buffer.read(MAX_SMILES_CHARACTERS * 4 + 1)
    if len(raw) > MAX_SMILES_CHARACTERS * 4:
        return fail("SMILES 超过 4096 字符上限")
    try:
        smiles = raw.decode("utf-8").strip()
    except UnicodeDecodeError:
        return fail("SMILES 必须是 UTF-8 文本")
    if not smiles:
        return fail("SMILES 不能为空")
    if len(smiles) > MAX_SMILES_CHARACTERS:
        return fail("SMILES 超过 4096 字符上限")
    try:
        from rdkit import Chem, RDLogger
        from rdkit.Chem import Descriptors, Lipinski, rdMolDescriptors
    except Exception:
        return fail("当前 Python 环境缺少 RDKit，无法计算分子描述符", code=3)

    RDLogger.DisableLog("rdApp.*")
    try:
        molecule = Chem.MolFromSmiles(smiles)
    except Exception:
        molecule = None
    if molecule is None:
        return fail("无效 SMILES，RDKit 无法解析该结构")

    result = {
        "ok": True,
        "scriptVersion": SCRIPT_VERSION,
        "generatedAt": datetime.now(timezone.utc).isoformat(),
        "rdkitVersion": getattr(__import__("rdkit"), "__version__", "unknown"),
        "canonicalSMILES": Chem.MolToSmiles(molecule, isomericSmiles=True),
        "formula": rdMolDescriptors.CalcMolFormula(molecule),
        "molecularWeight": Descriptors.MolWt(molecule),
        "exactMass": Descriptors.ExactMolWt(molecule),
        "logP": Descriptors.MolLogP(molecule),
        "tpsa": rdMolDescriptors.CalcTPSA(molecule),
        "hydrogenBondDonors": Lipinski.NumHDonors(molecule),
        "hydrogenBondAcceptors": Lipinski.NumHAcceptors(molecule),
        "rotatableBonds": Lipinski.NumRotatableBonds(molecule),
        "ringCount": rdMolDescriptors.CalcNumRings(molecule),
        "heavyAtomCount": molecule.GetNumHeavyAtoms(),
        "formalCharge": Chem.GetFormalCharge(molecule),
    }
    print(json.dumps(result, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
