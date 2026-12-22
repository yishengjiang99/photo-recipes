#!/usr/bin/env python3
"""Generate a tiny dummy Core ML recipe scorer for the test bundle.

This is plumbing only — NOT a trained model. It exists so
`CoreMLRecipeScorerTests` can verify the model loads, `score()` maps
outputs onto the auto-select recipes, and the dummy is not silently
replaced by the JSON fallback.

Built with the MIL builder (the coremltools 9.0 sklearn converter is
incompatible with modern sklearn, and this avoids the dependency):
  input:  one fp32 multiarray "features" of shape (45,),
          in SceneFeatures.vectorFeatureNames order
  output: one fp32 multiarray of shape (8,), softmaxed (name varies by
          converter backend — CoreMLRecipeScorer accepts any 8-wide
          multiarray output). Index i is SceneFeatures.autoSelectCandidates[i]:
            0 sharp-front-to-back
            1 blur-moving-subjects
            2 panning-sharp-subject
            3 hdr-brights-darks
            4 portrait-pop
            5 sharp-and-in-focus
            6 leading-lines
            7 minimalist-photos
          (`get-down-low` and `exposure-triangle-cheatsheet` are library-only
          and are not model classes.)

The production contract (scripts/train-recipe-scorer/README.md) also
accepts a classifier with a "classProbability" dict; CoreMLRecipeScorer
handles both output forms.

Run: python3 scripts/dev/generate-dummy-scorer-model.py
Output: ios/PhotoRecipesTests/Resources/DummyScorer.mlmodel
"""
import numpy as np
import coremltools as ct
from coremltools.converters.mil import Builder as mb
from coremltools.converters.mil.mil import types

# Keep in lockstep with SceneFeatures.autoSelectCandidates (Swift).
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
assert N_CLASSES == 8, N_CLASSES

rng = np.random.default_rng(7)
# Larger scale than a near-uniform softmax so some inputs clear the
# Phase 4 confidence threshold (0.5) and score() exercises the Core ML path.
W = rng.normal(scale=0.8, size=(N_CLASSES, 45)).astype(np.float32)
b = rng.normal(scale=0.4, size=(N_CLASSES,)).astype(np.float32)


@mb.program(
    input_specs=[mb.TensorSpec(shape=(45,), dtype=types.fp32)]
)
def prog(features):
    logits = mb.linear(x=features, weight=W, bias=b)
    probs = mb.softmax(x=logits, axis=-1)
    return probs


mlmodel = ct.convert(
    prog,
    convert_to="neuralnetwork",
    inputs=[ct.TensorType(name="features", shape=(45,), dtype=np.float32)],
    outputs=[ct.TensorType(name="probabilities", dtype=np.float32)],
)
mlmodel.author = "Photo Recipes (dummy test model — not trained)"
mlmodel.license = "Test plumbing only"
mlmodel.short_description = (
    "Dummy 45-feature softmax for CoreMLRecipeScorerTests. "
    "Input 'features' (45,) in SceneFeatures.vectorFeatureNames order; "
    "output 8-wide probabilities in SceneFeatures.autoSelectCandidates order. "
    "NOT a trained recipe scorer."
)
mlmodel.user_defined_metadata["autoSelectCandidates"] = ",".join(AUTO_SELECT_CANDIDATES)

spec = mlmodel.get_spec()
# NeuralNetwork conversion leaves the output shape empty; pin it to (8,)
# so the contract is visible in the spec, matching the inner-product width.
out = spec.description.output[0]
if out.type.multiArrayType.shape:
    del out.type.multiArrayType.shape[:]
out.type.multiArrayType.shape.append(N_CLASSES)
mlmodel = ct.models.MLModel(spec)

out_path = "ios/PhotoRecipesTests/Resources/DummyScorer.mlmodel"
mlmodel.save(out_path)
print("wrote", out_path)
spec = mlmodel.get_spec()
print("inputs:", [(i.name, list(i.type.multiArrayType.shape)) for i in spec.description.input])
print("outputs:", [(o.name, list(o.type.multiArrayType.shape)) for o in spec.description.output])
nn = spec.neuralNetwork
for layer in nn.layers:
    if layer.WhichOneof("layer") == "innerProduct":
        print("innerProduct outputChannels:", layer.innerProduct.outputChannels)
        assert layer.innerProduct.outputChannels == N_CLASSES
print("candidates:", AUTO_SELECT_CANDIDATES)
