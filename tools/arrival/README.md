# Arrival network

A small network that compares the board before and after a throw and points at the tip that arrived. `DartArrivalModel.swift` runs it from `Modules/DartCamera/Resources/DartArrival.bin`. It needs no CoreML conversion, and the Linux replay runs the same code as the iPad.

`board_numbers.py DATASET Modules/DartCamera/Resources/DartNumbers.bin` averages the 20 printed numbers that `DartNumberRing.swift` looks for. Run it again for a board with a different typeface.

The shipped weights and numbers were made from [dartscribe](https://huggingface.co/datasets/geforcefan/dartscribe) by geforcefan, licensed [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/).

Train it again when the camera, darts or board change enough that the replay or the office board gets worse.

```sh
pip install -r tools/arrival/requirements.txt
hf download geforcefan/dartscribe --repo-type dataset --local-dir DATASET   # 2 GB
python tests/vision/real/predict.py DATASET TIPS --jobs 12

cd tools/arrival
python data.py DATASET ../../TIPS WORK                 # about 20 GB of decoded pictures
python train.py WORK X0.bin --hold-out 0               # never sees the `tune` half
python train.py WORK X1.bin --hold-out 1               # never sees the `test` half
python train.py WORK DartArrival.bin                   # everything, for the app
```

Judge a recipe only on sessions its weights have not seen. The replay picks the right copy:

```sh
tests/vision/real/run.sh DATASET TIPS --visits 999 --split tune --arrival 'X{fold}.bin'
```

The weights that ship have seen every session, so a replay with them proves nothing.
