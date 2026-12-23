#!/usr/bin/env python3
"""Convert a trained recipe-scorer model.json into RecipeScorer.mlmodel.

The offline trainer (`train.mjs`) writes multinomial logistic-regression
weights, not a Core ML file. This script is the drop-in bridge:

  input:  one fp32 multiarray "features" of shape (45,),
          in SceneFeatures.vectorFeatureNames order
  output: one fp32 multiarray of shape (8,), softmaxed.
          Index i is SceneFeatures.autoSelectCandidates[i].

Temperature from model.json is baked into the linear weights so the
on-device max probability matches the calibrated offline eval. Intent
and scene-label boosts stay on the Swift side (`RecipeScoreAdjuster`).

This script does not train, does not invent labels, and does not copy
the dummy test model. Only convert a model.json produced from real
labeled telemetry. Never commit the .mlmodel; it is a build input.

  python3 scripts/train-recipe-scorer/export-coreml.py \\
      --model /tmp/scorer/model.json \\
      --out /tmp/scorer/RecipeScorer.mlmodel

To make shadow scoring run in a local or TestFlight build, place that
file at ios/PhotoRecipes/Resources/RecipeScorer.mlmodel and regenerate
the Xcode project (`cd ios && xcodegen generate`). CoreMLRecipeScorer
loads RecipeScorer.mlmodelc from the app bundle. A missing file keeps
the JSON fallback. Serving stays JSON unless the experimental Settings
toggle is on.
"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

import numpy as np

FEATURE_DIM = 45
AUTO_SELECT_CANDIDATES = [
    "sharp-front-to-back",
    "blur-moving-subjects",
    "panning-sharp-subject",
    "hdr-brights-darks",
    "portrait-pop",
    "sharp-and-in-focus",
    "leading-lines",
    "minimalist-photos",
]
N_CLASSES = len(AUTO_SELECT_CANDIDATES)


def load_model(path: Path) -> dict:
    raw = json.loads(path.read_text())
    if not isinstance(raw, dict):
        raise SystemExit(f"{path} is not a model.json object")
    classes = raw.get("classes")
    weights = raw.get("weights")
    bias = raw.get("bias")
    feature_dim = int(raw.get("featureDim") or 0)
    temperature = float(raw.get("temperature") or 1.0)
    if classes != AUTO_SELECT_CANDIDATES:
        raise SystemExit(
            "model.json classes must match SceneFeatures.autoSelectCandidates "
            f"in order; got {classes!r}"
        )
    if feature_dim != FEATURE_DIM:
        raise SystemExit(f"model.json featureDim {feature_dim} != {FEATURE_DIM}")
    if not (isinstance(weights, list) and len(weights) == N_CLASSES):
        raise SystemExit("model.json weights must be 8 rows")
    if not (isinstance(bias, list) and len(bias) == N_CLASSES):
        raise SystemExit("model.json bias must have 8 values")
    w = np.asarray(weights, dtype=np.float32)
    b = np.asarray(bias, dtype=np.float32)
    if w.shape != (N_CLASSES, FEATURE_DIM):
        raise SystemExit(f"weights shape {w.shape} != {(N_CLASSES, FEATURE_DIM)}")
    if not np.isfinite(w).all() or not np.isfinite(b).all():
        raise SystemExit("model.json contains non-finite weights")
    if not np.isfinite(temperature) or temperature <= 0:
        raise SystemExit(f"invalid temperature {temperature}")
    # Bake T into the logits: softmax(z / T) == softmax((W/T)x + b/T).
    scale = np.float32(1.0 / max(temperature, 1e-3))
    return {
        "weights": w * scale,
        "bias": b * scale,
        "temperature": temperature,
        "source": raw,
    }


def refuse_dummy_destination(out: Path) -> None:
    resolved = out.resolve()
    if resolved.name.lower().startswith("dummyscorer"):
        raise SystemExit("refusing to write DummyScorer; that file is test plumbing only")
    parts = {p.lower() for p in resolved.parts}
    if "photorecipestests" in parts:
        raise SystemExit("refusing to write a trained model into the test bundle")


def convert(model: dict, out: Path) -> None:
    import coremltools as ct
    from coremltools.converters.mil import Builder as mb
    from coremltools.converters.mil.mil import types

    weights = model["weights"]
    bias = model["bias"]

    @mb.program(input_specs=[mb.TensorSpec(shape=(FEATURE_DIM,), dtype=types.fp32)])
    def prog(features):
        logits = mb.linear(x=features, weight=weights, bias=bias)
        probs = mb.softmax(x=logits, axis=-1)
        return probs

    mlmodel = ct.convert(
        prog,
        convert_to="neuralnetwork",
        inputs=[ct.TensorType(name="features", shape=(FEATURE_DIM,), dtype=np.float32)],
        outputs=[ct.TensorType(name="probabilities", dtype=np.float32)],
    )
    mlmodel.author = "ProTune recipe scorer"
    mlmodel.license = "Proprietary"
    mlmodel.short_description = (
        "Trained 45-feature recipe scorer. Input 'features' (45,) in "
        "SceneFeatures.vectorFeatureNames order; output 8-wide probabilities "
        "in SceneFeatures.autoSelectCandidates order. Temperature is baked in."
    )
    mlmodel.user_defined_metadata["autoSelectCandidates"] = ",".join(AUTO_SELECT_CANDIDATES)
    mlmodel.user_defined_metadata["featureDim"] = str(FEATURE_DIM)
    mlmodel.user_defined_metadata["temperature"] = f"{model['temperature']:.6g}"
    mlmodel.user_defined_metadata["trained"] = "1"

    spec = mlmodel.get_spec()
    nn_out = spec.description.output[0]
    if nn_out.type.multiArrayType.shape:
        del nn_out.type.multiArrayType.shape[:]
    nn_out.type.multiArrayType.shape.append(N_CLASSES)
    mlmodel = ct.models.MLModel(spec)
    out.parent.mkdir(parents=True, exist_ok=True)
    mlmodel.save(str(out))

    spec = mlmodel.get_spec()
    inputs = [(i.name, list(i.type.multiArrayType.shape)) for i in spec.description.input]
    outputs = [(o.name, list(o.type.multiArrayType.shape)) for o in spec.description.output]
    if inputs != [("features", [FEATURE_DIM])]:
        raise SystemExit(f"unexpected Core ML inputs: {inputs}")
    if len(outputs) != 1 or outputs[0][1] != [N_CLASSES]:
        raise SystemExit(f"unexpected Core ML outputs: {outputs}")
    for layer in spec.neuralNetwork.layers:
        if layer.WhichOneof("layer") == "innerProduct":
            if layer.innerProduct.outputChannels != N_CLASSES:
                raise SystemExit("innerProduct width is not 8")
    print("wrote", out)
    print("inputs:", inputs)
    print("outputs:", outputs)
    print("candidates:", AUTO_SELECT_CANDIDATES)
    print("baked temperature:", model["temperature"])


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--model", required=True, help="trained model.json from train.mjs")
    parser.add_argument("--out", required=True, help="destination RecipeScorer.mlmodel")
    args = parser.parse_args(argv)
    model_path = Path(args.model)
    out_path = Path(args.out)
    if not model_path.is_file():
        raise SystemExit(f"missing {model_path}")
    refuse_dummy_destination(out_path)
    convert(load_model(model_path), out_path)
    return 0


if __name__ == "__main__":
    sys.exit(main())
