# Bullinger handwriting recognition and place extraction

This module reads handwritten Latin and German letters from the Bullinger correspondence. Given a scanned page, it returns each line’s text, its position on the image and the places mentioned in it. The [ASE Manuscript Project](../README.md) uses these results to highlight lines in the viewer and show resolved places on the map.

[Run the pipeline](#setup-and-deployment) · [Read the output](#reading-the-output) · [Connect the web app](#web-service) · [Evaluation](#evaluation) · [Four-model comparison](#four-model-comparison) · [Reproduce the experiments](#reproduction)

## From handwriting to a place

![Handwritten line from Bullinger letter 611](examples/611_01_r1l31.png)

In this [saved example](examples/expected_places.jsonl), TrOCR reads `Basileę ultimo iulii 1549.` The place detector marks **Basileę**. A historical spelling list links it to **Basel** (Bullinger ID `l28`). The viewer keeps the original spelling so readers can check it against the image.

| Stage | Method | Output |
| --- | --- | --- |
| Find lines | Estimate page tilt and trace the upper and lower contours of each line | Ordered crops, bounding boxes and polygons |
| Read handwriting (HTR) | Public Bullinger TrOCR with 8-beam decoding | One transcription per crop |
| Detect place names (NER) | Fine-tuned multilingual BERT (mBERT) plus historical spelling lists | Text spans and candidate place IDs |
| Resolve places in the web app | The backend checks candidates against the official locality list | Unambiguous places with coordinates and a country code enter the map |

The service uses the public handwriting model without reranking. We also [trained and evaluated our own TrOCR model](#handwriting-model-selection). For place extraction, you can switch from mBERT to GLiNER in the command-line tools.

## Setup and deployment

Use Python 3.10 on macOS, Linux or WSL. The first installation downloads about 3 GB of model files. CPU inference works without a GPU.

```sh
git clone https://github.com/ethanganz/ase-manuscript-project.git
cd ase-manuscript-project/HTR-NLP
python3.10 -m venv .venv-nlp
.venv-nlp/bin/python -m pip install -r requirements.txt
.venv-nlp/bin/python scripts/install_models.py
```

If you already have the team repository, start in `HTR-NLP/` and skip the first two commands. Run all examples below from this directory. The [installer](scripts/install_models.py) downloads both default models and checks the downloads against their SHA-256 hashes. Once installed, they can run offline.

### Try the included line

This example skips page segmentation because the image already contains one line. Use fresh output paths for each run.

```sh
.venv-nlp/bin/python scripts/transcribe_images.py \
  --images examples/611_01_r1l31.png --device cpu \
  --output outputs/example_htr.jsonl

.venv-nlp/bin/python scripts/extract_places.py \
  --input outputs/example_htr.jsonl \
  --output outputs/example_places.jsonl
```

Open `outputs/example_places.jsonl` and look for `Basileę` in the `places` array. Each JSONL line contains one record. Model and library versions can affect the exact transcription.

### Process a full page

Replace the image path with a scan of one page. Choose an output directory that does not yet exist.

```sh
.venv-nlp/bin/python scripts/run_page_pipeline.py \
  --image /absolute/path/letter.jpg \
  --output-dir outputs/letter_complete \
  --page-id letter-001 --device auto
```

Open **`outputs/letter_complete/report.html`** to compare the line images, text and candidate places. For TrOCR, `auto` selects CUDA when available and CPU otherwise. On a supported Mac, pass `--device mps` to use Apple Silicon acceleration.

<details>
<summary>Inspect segmentation or try GLiNER</summary>

To inspect the crops before running recognition, run the splitter alone. Check `outputs/letter_lines/preview.png` for missed or merged lines. Add `--no-contours` to try rectangular crops.

```sh
.venv-nlp/bin/python scripts/page_segmentation_loose.py \
  --image /absolute/path/letter.jpg --output-dir outputs/letter_lines

.venv-nlp/bin/python scripts/transcribe_images.py \
  --images outputs/letter_lines/line_*.png --output outputs/letter_htr.jsonl
```

To compare GLiNER with mBERT, reuse the same text. The first command downloads GLiNER and its encoder resources. The next two commands use the same historical spelling lists.

```sh
.venv-nlp/bin/python scripts/download_model.py
.venv-nlp/bin/python scripts/extract_places.py \
  --input outputs/letter_htr.jsonl --output outputs/letter_mbert.jsonl
.venv-nlp/bin/python scripts/extract_places.py --gliner \
  --input outputs/letter_htr.jsonl --output outputs/letter_gliner.jsonl
```

See [HTR settings](configs/htr_inference.json) and [place extraction settings](configs/place_inference.json) for the beam count, generation limit, lexicon paths and GLiNER threshold. Use `--mbert PATH` to select another compatible local checkpoint.

</details>

## Reading the output

| Full-page output | What to check |
| --- | --- |
| `crops/preview.png` and `crops/manifest.json` | Reading order and line boundaries. Multi-column pages and dense marginal notes can cause errors. |
| `transcription.txt` | Plain text in line order |
| `htr.jsonl` and `places.jsonl` | Predictions before and after place extraction |
| `page_response.json` | Page dimensions and each line’s `bbox`, `polygon`, `text` and `places` |
| `bullinger_page_results.zip` | Portable copy of the page, crops, predictions and offline HTML report |

The line polygon locates handwriting **on the image**. A place span locates a name **in the text**. For example, `text[0:7]` selects `Basileę` in the sample above. Offsets count Unicode code points and exclude the end position.

The extractor labels a mention `candidate_for_review` for one lexicon match, `ambiguous` for multiple matches or `unmatched` for none. A candidate can lack coordinates. The backend stores all mentions with the line. Its [resolver](../backend/services/place_linker.py) decides which ones to include on the map.

## Web service

For repeated requests, the [HTTP service](service/app.py) loads both models once and processes one page at a time. After the standard setup, run the following commands.

```sh
.venv-nlp/bin/python -m pip install -r service/requirements.txt
.venv-nlp/bin/python -m uvicorn service.app:app --port 8000
```

From a second terminal, check readiness and submit an image.

```sh
curl --fail http://localhost:8000/health
curl --fail -F "image=@/absolute/path/letter.jpg" http://localhost:8000/transcribe
```

Set `HTR_SERVICE_URL=http://localhost:8000` in `backend/.env` when both processes run on the host. For [Docker Compose](../docker-compose.yml), enable the `htr` profile and use `http://htr:8000`. The [backend worker](../backend/services/htr_worker.py) queues pages, submits images and saves the returned lines. The standalone command also creates the HTML report and ZIP.

## Evaluation

We measured line segmentation, transcription and place detection separately. **Place F1 measures agreement on text spans.** It does not measure the accuracy of coordinates or the final map. Character and word error rates (CER and WER) are lower when transcriptions are better. Higher precision, recall and F1 indicate better detection.

### Whole-page evaluation

**How well does the application read a scanned page?** We used 10 pages from five letters. The edition provides 290 reference line regions. At a minimum intersection over union (IoU) of 0.50, rectangles matched 214 regions, deskewed rectangles matched 219 and contour polygons matched **251**. The contour method produced 300 crops, with 83.67% precision, 86.55% recall and 85.08% F1.

| Public Bullinger TrOCR | CER | WER |
| --- | ---: | ---: |
| Matched lines only | 18.94% | 35.03% |
| Whole pages, including missed and extra lines | 36.28% | 53.33% |

Missed and extra lines nearly doubled CER. If a page reads poorly, inspect the segmentation preview first.

**Which extractor found more places in those transcriptions?** Both systems processed the same 300 lines. A match requires the exact start and end positions of a place name and the location label (`LOC`).

| Extractor | Precision | Recall | F1 | Matches out of 56 |
| --- | ---: | ---: | ---: | ---: |
| GLiNER + aliases | 70.21% | 58.93% | 64.08% | 33 |
| **mBERT + aliases** | **72.73%** | **85.71%** | **78.69%** | **48** |

We chose mBERT with aliases for the web service. It found 15 more annotated mentions on these pages, with 18 unmatched predictions compared with 14 for GLiNER.

The [scoring script](evaluation/whole_page/score.py) excludes 11 regions with unreliable text and, for place scoring, three additional lines with cross-line locations. We automatically mapped the 56 eligible reference mentions to positions in the recognized text. We did not manually verify those boundaries. The sample is small, and overlap with the public model’s training data is unknown.

### Four-model comparison

**How did other NER systems perform?** During development we explored nine models and variants, including mBERT-CRF, CANINE, mDeBERTa, LatinBERT and hmBERT. We compared the four systems below on **1,887 fixed TrOCR lines** with 221 reference mentions. The German subset contained 927 lines and the Latin subset contained 960.

| Main extractor | Precision | Recall | Overall F1 | German F1 | Latin F1 |
| --- | ---: | ---: | ---: | ---: | ---: |
| GLiNER | 59.36% | 58.82% | 59.09% | 65.69% | 48.19% |
| mBERT | **76.47%** | 52.94% | 62.57% | 66.93% | **53.33%** |
| XLM-R | 62.73% | **62.44%** | 62.59% | 69.18% | 49.66% |
| BiLSTM-CNN-CRF | 65.09% | **62.44%** | **63.74%** | **71.08%** | 49.32% |

BiLSTM-CNN-CRF had the highest overall F1. mBERT had the highest precision and Latin F1. The overall F1 gap between BiLSTM-CNN-CRF and mBERT was 1.17 percentage points. A 95% bootstrap interval based on 5,000 resamples of letters within each language included zero (−3.00 to +5.55 points).

This exploratory comparison reused archived predictions and the same post-processing for all four systems, including GLiNER type information and fuzzy matching. Training procedures differed. The reference spans were automatically projected onto the transcriptions. The corpus and processing steps differ from the 300-line evaluation above, so the two mBERT scores cannot be read as a change over time.

### Effect of historical spellings

**What does the dictionary add to GLiNER?** We used edited text from 39 letters (357 paragraphs, 327 annotated mentions) to remove handwriting errors from this comparison. Each row keeps the confidence threshold fixed.

| GLiNER threshold | F1 without aliases | F1 with aliases | Gain in percentage points |
| --- | ---: | ---: | ---: |
| 0.4 | 54.95% | 69.17% | +14.22 |
| 0.8 | 47.19% | 70.42% | +23.23 |

At the preselected threshold of 0.8, aliases raised recall from 33.33% to 61.16%. This comparison measures the effect on GLiNER only. The official annotations may omit genuine mentions. See [all branches and counts](outputs/bullinger_htr_delivery/RESULTS.md).

### Handwriting model selection

We fine-tuned TrOCR on 20,000 lines, then adapted it for 500 steps with 20% German sampling. With language-model reranking, our model reached **13.39% CER and 38.61% WER** on 500 held-out, pre-cropped lines. The team used 246 separate validation lines to select settings.

For deployment, we compared the two checkpoints on [18 identical crops](evaluation/whole_page/paired_seed44_comparison.json) with usable references. Public Bullinger TrOCR had lower CER (14.34% versus 19.19%) and WER (36.49% versus 45.95%) on this small subset. The service uses that public checkpoint. The 500-line result describes the team’s training experiment.

## Reproduction

**Check the whole-page scores without downloading models.** Python 3.10 and the [archived predictions](evaluation/whole_page/) are sufficient. The script checks all four saved reports, including the paired TrOCR comparison.

```sh
python3 evaluation/whole_page/score.py
```

**Run the edited-text experiment.** After setup, cache GLiNER once and choose a fresh output directory.

```sh
.venv-nlp/bin/python scripts/download_model.py
.venv-nlp/bin/python outputs/bullinger_htr_delivery/scripts/run_official_ner.py \
  --output-dir outputs/official_ner_run01
```

**Four-model comparison.** The table summarizes a separate development run. Its archived predictions are outside this repository, so the commands above do not reproduce it.

- [Local reproduction guide](docs/REPRODUCTION.md) covers crop verification, optional reranking, evaluation against references and split manifests.
- [Training guide](outputs/bullinger_htr_delivery/TRAINING.md) lists the Drive datasets, checkpoints and saved candidates required by the [Colab notebook](outputs/bullinger_htr_delivery/Bullinger_Clean_Colab.ipynb). Select a task explicitly in the notebook.

## Sources and attribution

- **Manuscript images and line transcriptions.** [Bullinger HTR dataset](https://github.com/pstroe/bullinger-htr). See the [dataset documentation](docs/DATASET_README.md) and [CC BY-SA 4.0 license](docs/DATASET_LICENSE).
- **Edited letters and place annotations.** Scheurer, Müller, Schroffenegger, Ströbel and Volk (2025), *Bullinger Digital Briefkorpus*, University of Zurich. [TEI source at revision dc9fb52](https://github.com/stazh/bullinger-korpus-tei/tree/dc9fb5290c210023a6a9182e8e3102c1f6dff734), CC BY-NC-ND 3.0 CH. The analysis preserves the original XML.
- **Model sources.** [Public Bullinger TrOCR](https://huggingface.co/pstroe/bullinger-general-model/tree/be32c883a4deb812ab6f461ae79f583c3f9edc53), [project mBERT checkpoint](https://github.com/sssstong55t-sudo/Bullinger_htr/releases/tag/v1.0.0-mbert-20261022) and [pretrained GLiNER](https://huggingface.co/urchade/gliner_multi-v2.1/tree/443d26d654e0324125a96bebd8e796c14ff2efe6). The team fine-tuned mBERT on the edition’s place annotations and used GLiNER without further training.

Dataset licenses and model terms apply separately.
