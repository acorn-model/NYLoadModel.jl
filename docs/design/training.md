# Design: the training method

This page says how the networks are trained and how the code was checked. You don't need it to use the model.

## The method

Each network has two hidden layers of 100 units (ReLU) and a linear output. The inputs are standardized. A published
network is the mean of three, trained from different random starts.

The layers, starting weights, batches, penalty and rule for stopping are those of scikit-learn's `MLPRegressor` (version
1.9.1). A second implementation, in Python with scikit-learn, could then check the training step by step. The random
numbers differ between the languages, so the same seed gives different networks.

## Checks against scikit-learn

| Part | Result |
|---|---|
| Weekdays and holidays, 1980 to 2100 | identical |
| Reading the load files | same hours, loads equal to within 1e-12 MW |
| NREL's hourly added load | equal to within 1e-10 MW |
| Predictions from the same network | equal to within 1e-11 MW |
| Ten rounds of training from the same start | weights equal to within 1e-15 |
| Full training with the same random draws | weights equal to within 6e-13 |

Networks trained separately in the two languages were also compared, with the training temperatures of the older
networks. The difference in New York's annual energy and peak was no larger than the scatter among random starts. With
2016 left out, the error was 2.19% in Julia and 2.22% in Python.

ISO-NE's part of `src/ferc714.jl` was written later and has no such check.

To run the comparisons, check out the git tag `python-final` and follow `docs/parity.md` and `python/README.md` there.
