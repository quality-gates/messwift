# Reproduce the extraction benchmarks

These are measurement tools, not part of the messwift package. They use Apple Silicon hardware counters on macOS and Swift 6.4.4's release object layout. From a checkout of the **evidence** branch, use a separate messwift checkout that contains the tested revision:

```sh
bash bench/run.sh /path/to/messwift 9a0b03abe2e4dd423745bb2bf7060551a05df3c0
```

Use `SMOKE=1` to check the build and counts with small batches. `LONG=1` adds the sustained eight-worker run. Set `CLI=1` to also time the two release CLI fixtures. Run on an idle machine for capacity work. The harness prints medians [minimum,maximum], not error bars. `chip` reuses counter slots: total = 51.2M independent integer adds; parse = 30,000 source copies; diagnostics = 2,000 output-buffer copies. Divide payload by cycles for bytes per cycle. See `../results.txt` for the full interpretation, data and limitations.

The script works on a temporary archive, not the checkout. It first links the real core with the single-chain driver. For the queue experiment it changes two expressions in a temporary copy so worker count and work function can vary. Only the production mode extracts complete facts. The reference uses known offsets and sizes to construct the high-volume outputs; it does not analyze syntax. The larger shell stack in `within.py` accommodates the original baseline. It does not apply to normal tests, the queue or the shipped code.
