# Benchmark

This folder contains samples of blocks from Littré, the gold that a person authored for some of them, and the answers that models gave. The `decomposition` pass asks which stretches of a block are cited forms, and which text, if any, glosses each form.

Two documents in the `deep-littre` repository explain the rest:

- `docs/campaign/benchmark-regime.md` explains how samples are drawn and authored, and what a role and a frame are.
- The *Samples* section of `docs/campaign/decomposition-notes.md` tells the history of each sample.

## Samples

Every sample has a role. A `development` sample can be looked at freely, and can shape the guidance, the prompts and the rules. A `protected` sample measures the method, so its blocks, gold and model answers must not influence any of these. Its `manifest.toml` and `membership.tsv` are safe to read.

| sample | role | drawn from | blocks | gold | what it's for |
| --- | --- | --- | --- | --- | --- |
| `decomposition_development_001` | development | the population, before it left out HISTORIQUE and ÉTYMOLOGIE | 40 | 40, `human/pilot` | a practice run of the pass and the tools |
| `decomposition_development_002` | development | the population | 100 | 99 | developing the guidance and the prompts, and scoring them |
| `decomposition_development_003` | development | the population, the first 5,000 blocks of its order | 5,000 | none | agreement between models, the annotation pipeline, and trying later questions |
| `decomposition_development_004` | development | the population, drawn as `decomposition_protected` | 100 | 100 | developing the guidance and the prompts, and scoring them |
| `decomposition_development_005` | development | the population, drawn as `decomposition_protected_002` | 100 | 100 | developing the guidance and the prompts, and scoring them |
| `decomposition_protected_003` | protected | the population | 200 | 200 | the accuracy of each model and of the method |
| `decomposition_population_n244769_seed20260906_abc` | development | the population, the blocks whose headwords begin with A, B or C | 51,762 | none | the A–C runs; not committed |
| `decomposition_disagreement_development_001` | development | the blocks where the A–C runs disagree, headwords in A and B, by kind of disagreement | 150 | 21 | developing how disagreements are resolved |
| `decomposition_disagreement_protected_001` | protected | the blocks where the A–C runs disagree, headwords in C, by kind of disagreement | 100 | not committed | measuring how disagreements are resolved |
| `decomposition_disagreement_development_002` | development | every block where the replayed A–C runs disagree, except the protected ones | 4,062 | none | Opus's answers on the disagreements, for the accepted set |

Development 004 and 005 were drawn as protected samples, and then demoted because their items shaped the guidance. Their gold is as optimistic as the other development samples' gold.

## Layout

```text
benchmark/
	samples/<sample_id>/
		manifest.toml      how the sample was drawn
		membership.tsv     its blocks, in order
		surfaces.jsonl     the text of each block, as a model sees it
		strata.tsv         the kind of disagreement of each block, in a disagreement sample
		excluded.txt       the blocks left out when it was drawn, in a disagreement sample
		predictions/<run>/ a model's answers, and any replay or comparison of them
	gold/<role>/<sample_id>/
		decomposition/<letter>.jsonl  the gold records, one file per letter of the source
		session.tsv                   the time spent on each item, and any notes

prompts/<pass>/

tools/benchmark/
```

The tools in `tools/benchmark/` can be run again, and write under `benchmark/`. One-off scripts, drivers for a single experiment, and their outputs go in `scratch/` and aren't committed. A script moves into `tools/` once it is part of a method that produces published results.

## What's committed

The samples, the gold and the prompts are committed. The `predictions/` folders and the population samples are not, because they are too large for GitHub. Replays and comparisons are written inside them, so they aren't committed either.
