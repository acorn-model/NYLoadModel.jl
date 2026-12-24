# Builds the documentation site with Documenter. From the repository root, with the repository's own environment
# instantiated (julia --project=. -e 'using Pkg; Pkg.instantiate()'):
#
#     julia --project=docs -e 'using Pkg; Pkg.instantiate()'
#     julia --project=docs docs/make.jl
#
# and open docs/build/index.html. The pages stay where they are (README.md, docs/*.md and docs/design/*.md), so that
# they read the same on GitHub; this script copies them into docs/src, which git ignores, and writes the site to
# docs/build. On GitHub Actions (.github/workflows/docs.yml) it also publishes the site to the gh-pages branch.
#
# The tutorial is docs/tutorial.jl, a Literate.jl script. The build runs it, which downloads 12 MB from the package's
# releases and takes a few minutes, and writes its page with the output and plots, and a notebook without output for
# readers to download. Two arguments change that:
#
#     julia --project=docs docs/make.jl draft      # build the site without running the tutorial's code
#     julia --project=docs docs/make.jl notebook   # run the tutorial and write notebooks/tutorial.ipynb, with its
#                                                  # output, which is committed so that GitHub shows it; no site
#
# Run the second after changing docs/tutorial.jl, and commit the notebook with it.

# NYLoadModel and its dependencies load from the repository's environment, and Documenter from this folder's
pushfirst!(LOAD_PATH, normpath(joinpath(@__DIR__, "..")))

using Documenter
import JSON
import Literate
import NYLoadModel

const ROOT = normpath(joinpath(@__DIR__, ".."))
const SRC = joinpath(@__DIR__, "src")

const TUTORIAL = joinpath(@__DIR__, "tutorial.jl")

# The width and height that tables and other text output are printed to
const TEXT_SIZE = ("COLUMNS" => "120", "LINES" => "60")

if "notebook" in ARGS
    # The tutorial links to the site's pages; from notebooks/ the same pages are files in docs/
    in_repository(text) = replace(text, r"\]\(([a-z-]+\.md)\)" => s"](../docs/\1)")
    path = withenv(TEXT_SIZE...) do
        Literate.notebook(TUTORIAL, joinpath(ROOT, "notebooks"); name="tutorial", execute=true, credit=false,
                          preprocess=in_repository)
    end
    notebook = JSON.parsefile(path)
    for cell in notebook["cells"]
        outputs = get(cell, "outputs", [])
        for output in outputs
            # Makie shows a figure as a PNG image and as HTML that holds the same image; keeping only the PNG halves
            # the file
            data = get(output, "data", Dict())
            haskey(data, "image/png") && delete!(data, "text/html")
        end
        # Julia lists the packages that it compiles
        filter!(o -> !(get(o, "output_type", "") == "stream" &&
                       occursin(r"^Precompiling packages", join(o["text"]))), outputs)
    end
    write(path, JSON.json(notebook, 1))
    exit()
end

# Each page of the site and the file in the repository it comes from
const GUIDE = ["How the load is modeled" => "model",
               "Temperatures and networks" => "temperatures",
               "New York's load" => "new-york",
               "Electrification levels" => "levels",
               "The neighbors' load" => "neighbors",
               "Training the networks" => "training",
               "Accuracy" => "accuracy",
               "Commands" => "commands",
               "Data sources" => "data"]
const DESIGN = ["New York's load" => "new-york",
                "Electric vehicles" => "ev",
                "The neighbors' load" => "neighbors",
                "The training method" => "training"]
const COPIED = ["index.md" => "README.md";
                ["$f.md" => joinpath("docs", "$f.md") for (_, f) in GUIDE];
                ["design/$f.md" => joinpath("docs", "design", "$f.md") for (_, f) in DESIGN]]

# The tutorial's page, which write_tutorial makes, with the files whose links lead to it
const TUTORIAL_FILES = ["tutorial.md" => joinpath("docs", "tutorial.jl"),
                        "tutorial.md" => joinpath("notebooks", "tutorial.ipynb")]

"""
    escape_dollars(text)

`text` with each `\$` outside code escaped, since Documenter reads a bare `\$` in Markdown as Julia interpolation (as
in \$/MWh) and a pair of them as math. Code spans may run over a line break; a blank line or a code fence ends one.
"""
function escape_dollars(text)
    fenced = in_span = false
    lines = map(split(text, '\n')) do line
        if startswith(lstrip(line), "```")
            fenced = !fenced
            in_span = false
            return line
        end
        fenced && return line
        isempty(strip(line)) && (in_span = false)
        out = IOBuffer()
        for c in line
            c == '`' && (in_span = !in_span)
            c == '$' && !in_span && print(out, '\\')
            print(out, c)
        end
        return String(take!(out))
    end
    return join(lines, '\n')
end

"""
    site_link(link, page, source)

The address on the site of `link`, a link in the repository's file `source`, which becomes the site's `page`. A link to
a file that is a page of the site goes to that page, and one to any other file to the file on GitHub. Web addresses and
links within the page stay as they are.
"""
function site_link(link, page, source)
    (startswith(link, "#") || occursin(r"^[a-z]+:", link)) && return link
    path, anchor = match(r"^([^#]*)(#.*)?$", link)
    file = replace(normpath(joinpath(dirname(source), path)), '\\' => '/')
    pages = vcat(COPIED, TUTORIAL_FILES)
    at = findfirst(p -> replace(last(p), '\\' => '/') == file, pages)
    at === nothing && return "https://github.com/acorn-model/NYLoadModel.jl/blob/main/$(file)$(something(anchor, ""))"
    target = first(pages[at])
    return replace(relpath(target, isempty(dirname(page)) ? "." : dirname(page)), '\\' => '/') * something(anchor, "")
end

"""
    copy_page(page, source)

Write `source` (a path relative to the repository root) to docs/src/`page`, with its dollar signs escaped
(`escape_dollars`), its relative links pointed at the site's pages (`site_link`), and the site's "Edit on GitHub" link
pointed at `source`.
"""
function copy_page(page, source)
    text = escape_dollars(read(joinpath(ROOT, source), String))
    text = replace(text, r"(?<=\]\()[^()\s]+(?=\))" => link -> site_link(link, page, source))
    target = joinpath(SRC, page)
    mkpath(dirname(target))
    edit = replace(relpath(joinpath(ROOT, source), dirname(target)), '\\' => '/')
    write(target, "```@meta\nEditURL = \"$(edit)\"\n```\n\n", text)
    return
end

"""
    write_tutorial(; run)

Write the tutorial's page, docs/src/tutorial.md, and its notebook, docs/src/tutorial.ipynb, from docs/tutorial.jl.
With `run`, Literate runs the code and puts its output and plots in the page; the notebook has no output either way.
"""
function write_tutorial(; run)
    edit = replace(relpath(TUTORIAL, SRC), '\\' => '/')
    meta(text) = "# ```@meta\n# EditURL = \"$(edit)\"\n# ```\n\n" * text
    # The CommonMark flavor writes a table as text and a figure as a PNG file beside the page; Literate's Documenter
    # flavor would put both in the page as HTML, the figure as a large inline image
    withenv(TEXT_SIZE...) do
        Literate.markdown(TUTORIAL, SRC; name="tutorial", execute=run, flavor=Literate.CommonMarkFlavor(),
                          preprocess=meta, credit=false)
    end
    Literate.notebook(TUTORIAL, SRC; name="tutorial", execute=false, credit=false)
    return
end

# The functions of the API page, by task: each name, with what it is for. Every other docstring of the package goes to
# the developers' page.
const API_GROUPS = [
    "Get networks and temperatures" => [
        "published_path" => "download the older published networks and series",
        "published_names" => "list the names of the published files",
        "load_model" => "read a trained network",
        "read_zonal_temperature" => "read New York's temperatures",
        "read_zone_temperatures" => "read the neighbors' temperatures",
        "fill_gaps" => "fill the gaps of station records",
        "complete_years" => "list the years with every hour",
        "has_full_year" => "check one year",
    ],
    "Predict load" => [
        "predict" => "predict hourly load with any model",
        "standard_hours" => "list the 8,760 hours of a weather year",
        "ZONES" => "New York's load zones",
        "BaselineModel" => "a network for the baseline or for a neighbor",
        "SectorModel" => "a network for the heat pumps of one sector",
    ],
    "Electric vehicles" => [
        "EVModel" => "the model of charging",
        "ev_fleet" => "the package's number of vehicles by zone",
        "scale_fleet" => "change the total number of vehicles",
        "ev_curves" => "make the charging curves",
        "ev_curve" => "read one value of a charging curve",
        "read_ev_profiles" => "read EVI-Pro Lite's files",
    ],
    "Electrification levels" => [
        "statewide" => "one level for every zone",
        "apply_levels" => "scale a component by its levels",
        "calibrate_levels" => "find the levels that add a given energy",
        "Adoption" => "a level given directly",
        "RelativeToEFS" => "a level relative to a scenario",
        "scenario_levels" => "set the level of each component",
        "target_levels" => "find the levels that match a target load",
        "full_adoption_series" => "each component at a level of 1",
        "write_levels_json" => "write the levels for ACORN",
        "download_efs" => "download an EFS scenario",
        "read_efs" => "read one state's EFS load",
        "efs_growth" => "the energy that a scenario adds",
    ],
    "Write ACORN's files" => [
        "build" => "write New York's series and bus tables",
        "write_series" => "write one component's series",
        "write_config" => "write one component's bus table",
        "baseline_participation" => "each bus's share of the baseline",
        "sector_participation" => "each bus's share of the heat pumps' load",
    ],
    "The neighbors" => [
        "region_series" => "predict the neighbors' load for a year",
        "write_region_series" => "write the neighbors' series",
        "region_temperature_of" => "average the zones' temperatures of a neighbor",
        "load_share" => "read `PJM_East`'s share of PJM's load",
        "split_pjm" => "split PJM's load in two",
        "neighbor_ev" => "the growth of the neighbors' vehicle load",
        "write_neighbor_ev" => "write the neighbors' vehicle load",
        "zone_temperature" => "average grid cells into zones",
        "read_neighbor_weights" => "the places and populations of the zones",
    ],
    "Train networks" => [
        "read_load" => "read hourly load",
        "fit_baseline" => "train the baseline",
        "fit_sector" => "train the network of one building sector",
        "fit_region" => "train a neighbor's network",
        "fit_share" => "fit `PJM_East`'s share",
        "download_aggregates" => "download NREL's simulated load",
        "read_increase" => "read the load that an upgrade adds",
        "zone_target" => "the energy that an upgrade adds in each zone",
        "save_model" => "write a trained network",
        "save_share" => "write `PJM_East`'s share",
    ],
    "Run a command" => [
        "run_command" => "run a command of the shell from Julia",
    ],
]

const API = """
```@meta
CurrentModule = NYLoadModel
```

# API reference

The package exports no names. Call every function with the module's name, as in `NYLoadModel.predict`.

- A table of load or temperature is a `DataFrame` with a column `time` in UTC and one column per zone.
- Load is in MW, energy in TWh or MWh as each function says, and temperature in °C.
- In the examples, the files in `data/` are those of the current release
  ([Temperatures and networks](temperatures.md)).

Most of these steps can also be run from the shell, with the [commands](commands.md).

## Functions by task

| Task | Function | What it is for |
|:---|:---|:---|
$(join(["| $(i == 1 ? task : "") | [`$(name)`](@ref) | $(what) |"
        for (task, rows) in API_GROUPS for (i, (name, what)) in enumerate(rows)], "\n"))

$(join(["## $(task)\n\n```@docs\n$(join(first.(rows), "\n"))\n```" for (task, rows) in API_GROUPS], "\n\n"))

## The module

```@docs
NYLoadModel
```
"""

const INTERNALS = """
```@meta
CurrentModule = NYLoadModel
```

# Internal functions

This page is for developers of NYLoadModel.jl. It lists the docstrings of the package's other functions, types and
constants, in the order of the source files, and then the modules that read each source of load. They can change between
versions without notice. The functions a user calls are in the [API reference](api.md).

```@autodocs
Modules = [NYLoadModel]
Filter = x -> !any(y -> y === x, Main.API_OBJECTS)
```

## Readers of load data

```@autodocs
Modules = [NYLoadModel.NYISO, NYLoadModel.FERC714, NYLoadModel.IESO, NYLoadModel.EIA930, NYLoadModel.PJM]
```
"""

# The objects of the API page, which the developers' page leaves out
const API_OBJECTS = Any[NYLoadModel;
                        [getfield(NYLoadModel, Symbol(name)) for (_, rows) in API_GROUPS for (name, _) in rows]]

rm(SRC; recursive=true, force=true)
mkpath(SRC)
foreach(p -> copy_page(p...), COPIED)
write_tutorial(; run=!("draft" in ARGS))
write(joinpath(SRC, "api.md"), API)
write(joinpath(SRC, "internals.md"), INTERNALS)

makedocs(;
    sitename="NYLoadModel.jl",
    modules=[NYLoadModel],
    format=Documenter.HTML(;
        prettyurls=get(ENV, "CI", nothing) == "true",
        edit_link="main",
        size_threshold=400 * 1024,        # the API page is long
    ),
    pages=["Home" => "index.md",
           "Tutorial" => "tutorial.md",
           "User guide" => [title => "$f.md" for (title, f) in GUIDE],
           "Design notes" => [title => "design/$f.md" for (title, f) in DESIGN],
           "API reference" => "api.md",
           "For developers" => ["Internal functions" => "internals.md"]],
)

# makedocs takes the repository for its links from git; deploydocs needs it named
deploydocs(; repo="github.com/acorn-model/NYLoadModel.jl.git", devbranch="main")
