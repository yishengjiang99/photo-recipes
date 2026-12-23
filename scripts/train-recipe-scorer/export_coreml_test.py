#!/usr/bin/env python3
"""Spec-level tests for export-coreml.py. Prediction needs macOS Core ML."""
from __future__ import annotations

import json
import tempfile
import unittest
from pathlib import Path

import numpy as np

from importlib.machinery import SourceFileLoader

exporter = SourceFileLoader(
    "export_coreml",
    str(Path(__file__).resolve().parent / "export-coreml.py"),
).load_module()


def toy_model(temperature=1.0):
    weights = np.zeros((8, 45), dtype=np.float32)
    for c in range(8):
        weights[c, c] = 2.0
    return {
        "classes": list(exporter.AUTO_SELECT_CANDIDATES),
        "weights": weights.tolist(),
        "bias": [0.0] * 8,
        "temperature": temperature,
        "featureDim": 45,
    }


class ExportCoreMLTests(unittest.TestCase):
    def test_load_model_bakes_temperature(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "model.json"
            path.write_text(json.dumps(toy_model(temperature=0.5)))
            loaded = exporter.load_model(path)
            self.assertAlmostEqual(float(loaded["weights"][0, 0]), 4.0, places=5)
            self.assertEqual(loaded["temperature"], 0.5)

    def test_rejects_wrong_class_order(self):
        bad = toy_model()
        bad["classes"] = list(reversed(bad["classes"]))
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "model.json"
            path.write_text(json.dumps(bad))
            with self.assertRaises(SystemExit):
                exporter.load_model(path)

    def test_refuses_dummy_and_test_bundle_destinations(self):
        with self.assertRaises(SystemExit):
            exporter.refuse_dummy_destination(Path("/tmp/DummyScorer.mlmodel"))
        with self.assertRaises(SystemExit):
            exporter.refuse_dummy_destination(
                Path("ios/PhotoRecipesTests/Resources/RecipeScorer.mlmodel")
            )

    def test_convert_writes_45_to_8_contract(self):
        try:
            import coremltools as ct
        except ImportError:
            self.skipTest("coremltools not installed")
        with tempfile.TemporaryDirectory() as tmp:
            model_path = Path(tmp) / "model.json"
            out_path = Path(tmp) / "RecipeScorer.mlmodel"
            model_path.write_text(json.dumps(toy_model(temperature=1.25)))
            exporter.convert(exporter.load_model(model_path), out_path)
            self.assertTrue(out_path.is_file())
            spec = ct.models.MLModel(str(out_path)).get_spec()
            self.assertEqual(spec.description.input[0].name, "features")
            self.assertEqual(list(spec.description.input[0].type.multiArrayType.shape), [45])
            self.assertEqual(list(spec.description.output[0].type.multiArrayType.shape), [8])
            self.assertEqual(spec.description.metadata.userDefined["trained"], "1")
            self.assertNotIn("Dummy", spec.description.metadata.shortDescription)


if __name__ == "__main__":
    unittest.main()
