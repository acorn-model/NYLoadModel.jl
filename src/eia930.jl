"""
PJM's hourly demand by transmission zone from EIA-930's subregion files: download and preparation.

Form EIA-930 (Hourly and Daily Balancing Authority Operations Report) includes, for some balancing authorities, hourly
demand by subregion. EIA publishes it in half-year files,
`https://www.eia.gov/electricity/gridmonitor/sixMonthFiles/EIA930_SUBREGION_<year>_<Jan_Jun|Jul_Dec>.csv`, the first
of which is July-December 2018 (the address for January-June 2018 returns a web page, not data). EIA's data are in
the public domain; credit them as "Source: U.S. Energy Information Administration, Form EIA-930".

Each row has a balancing authority, a local date and hour number, a subregion, the demand in MW, and the local and UTC
times at the end of the hour. `read_file` keeps PJM's rows and reads the UTC time, which is unique in every hour,
including the hour that local time repeats in November; the hour begins one hour before it. PJM's 20 subregions are
its transmission zones; SUBREGIONS gives each code the zone's name in `neighbor_weights.csv`. OVEC, which joined PJM on
1 December 2018, has no subregion in the files.

PJM's subregion data begin in earnest on 18 September 2018 (`FIRST_HOUR`, local midnight). Before it there are only
1-8 July 2018 (Eastern time), and those days are not PJM's load: PSEG's 24 values on 2 July repeat those of 1 July,
and the sum of the 20 subregions peaks around 15:00 UTC, six hours before FERC Form 714's PJM total. From 9 July to
17 September every subregion is blank. `prepare` drops the hours before `FIRST_HOUR`.
"""
module EIA930

using CSV, DataFrames, Dates, Downloads, Statistics
using ..NYLoadModel: complete_hours, interpolate_inside!, wide

const BASE = "https://www.eia.gov/electricity/gridmonitor/sixMonthFiles/"
const HALVES = ("Jan_Jun", "Jul_Dec")
const FIRST = (2018, 2)                      # the first file: July-December 2018
const FIRST_HOUR = DateTime(2018, 9, 18, 4)  # PJM's first usable hour (UTC), 00:00 EDT on 18 September 2018
const HEADER = "\"Balancing Authority\""     # how a data file begins
const UTC_END = "UTC Time at End of Hour"
const TIME_FORMAT = dateformat"mm/dd/yyyy HH:MM:SS p"
# PJM's subregion codes and the transmission zones of neighbor_weights.csv (PJM_East, then PJM_Rest)
const SUBREGIONS = Dict("AE" => "AECO", "BC" => "BGE", "DPL" => "DPL", "JC" => "JCPL", "PE" => "PECO",
                        "PEP" => "PEPCO", "PS" => "PSEG", "RECO" => "RECO", "AEP" => "AEP", "AP" => "APS",
                        "ATSI" => "ATSI", "CE" => "COMED", "DAY" => "DAY", "DEOK" => "DEOK", "DOM" => "DOM",
                        "DUQ" => "DUQ", "EKPC" => "EKPC", "ME" => "METED", "PN" => "PENELEC", "PL" => "PPL")
const ZONES = ["AECO", "BGE", "DPL", "JCPL", "PECO", "PEPCO", "PSEG", "RECO", "AEP", "APS", "ATSI", "COMED", "DAY",
               "DEOK", "DOM", "DUQ", "EKPC", "METED", "PENELEC", "PPL"]
const MAX_RATIO = 3.0        # a load above 3 times, or below a third of, the zone's median is treated as missing
const SPIKE = 0.25           # so is a load more than 25% above both neighboring hours, or 25% below both

file_name(year::Integer, half::Integer) = "EIA930_SUBREGION_$(year)_$(HALVES[half]).csv"

"""The half-years (year, 1 or 2) from `first_year` to `last_year` that have a subregion file: from July 2018."""
halves(first_year::Integer, last_year::Integer) =
    [(y, h) for y in first_year:last_year for h in 1:2 if (y, h) >= FIRST]

"""Whether `path` begins as EIA's data files do, rather than, say, with a web page."""
is_data_file(path::AbstractString) = open(io -> String(read(io, length(HEADER))), path) == HEADER

"""
    download(first_year, last_year, out_dir; verbose=true)

Download the half-year subregion files of `first_year` to `last_year` (from July 2018) to `out_dir`, and return their
paths. A file already in `out_dir` is not downloaded again. EIA revises recent months and posts the current
half-year's file as it fills, so a file of the last six months or so may change later.
"""
function download(first_year::Integer, last_year::Integer, out_dir::AbstractString; verbose::Bool=true)
    hs = halves(first_year, last_year)
    isempty(hs) && throw(ArgumentError("EIA-930's subregion files start in July 2018"))
    mkpath(out_dir)
    paths = String[]
    for (y, h) in hs
        p = joinpath(out_dir, file_name(y, h))
        if !isfile(p)
            verbose && println("downloading $(basename(p))")
            Downloads.download(BASE * basename(p), p * ".part")
            is_data_file(p * ".part") || throw(ArgumentError("$(BASE * basename(p)) did not return a data file"))
            mv(p * ".part", p)
        end
        push!(paths, p)
    end
    return paths
end

"""
    read_file(path; ba="PJM")

One half-year file's rows for balancing authority `ba`, as a long table: `time` (UTC hour beginning), `zone` (PJM's
transmission zone, from SUBREGIONS) and `load` (MW; `missing` where the file has no value). A PJM subregion code not
in SUBREGIONS is an error.
"""
function read_file(path::AbstractString; ba::AbstractString="PJM")
    is_data_file(path) || throw(ArgumentError("$path is not an EIA-930 data file"))
    f = CSV.File(path; select=["Balancing Authority", "Sub-Region", "Demand (MW)", UTC_END],
                 types=Dict("Balancing Authority" => String, "Sub-Region" => String, UTC_END => String,
                            "Demand (MW)" => Float64), stringtype=String)
    df = DataFrame(f)
    df = df[coalesce.(df[!, "Balancing Authority"] .== ba, false), :]
    codes = df[!, "Sub-Region"]
    unknown = sort(setdiff(unique(codes), keys(SUBREGIONS)))
    isempty(unknown) || throw(ArgumentError("$path: $ba subregions with no transmission zone: $unknown"))
    return DataFrame("time" => DateTime.(df[!, UTC_END], TIME_FORMAT) .- Hour(1),
                     "zone" => [SUBREGIONS[c] for c in codes], "load" => df[!, "Demand (MW)"])
end

"""
    screen(x; max_ratio=MAX_RATIO, spike=SPIKE)

A copy of the hourly series `x` (one value per hour, NaN where missing) with implausible values set to NaN: those
above `max_ratio` times the median of `x` or below the median divided by `max_ratio`, and one-hour spikes, values more
than `spike` (as a fraction) above both neighboring hours or below both. From 18 September 2018 to 13 December 2026
the two rules remove 25 values in 10 zones, among them two hours of DOM's load on 19 October 2021 (about 10⁹ MW),
COMED's 142,142 MW on 3 September 2020 and AEP's 29,023 MW between hours of 12,794 and 13,359 MW on 1 December 2019.
"""
function screen(x::AbstractVector{Float64}; max_ratio::Real=MAX_RATIO, spike::Real=SPIKE)
    known = filter(!isnan, x)
    isempty(known) && return copy(x)
    m = median(known)
    y = [v > max_ratio * m || v < m / max_ratio ? NaN : v for v in x]
    out = copy(y)
    for i in 2:(length(y) - 1)
        a, b, c = y[i - 1], y[i], y[i + 1]
        (isnan(a) || isnan(b) || isnan(c)) && continue
        if (b > (1 + spike) * a && b > (1 + spike) * c) || (b < (1 - spike) * a && b < (1 - spike) * c)
            out[i] = NaN
        end
    end
    return out
end

"""
    prepare(raw_dir, first_year, last_year; max_interp_hours=3)

PJM's hourly load (MW) by transmission zone in UTC, from the half-year files in `raw_dir`: a `time` column (hour
beginning, from `FIRST_HOUR`) and the columns ZONES. A load of 0 MW or less is treated as missing, and so are the
values `screen` finds implausible. Up to `max_interp_hours` hours of each gap are then filled by linear interpolation
(the first ones, if the gap is longer); the rest stay missing (NaN).
"""
function prepare(raw_dir::AbstractString, first_year::Integer, last_year::Integer; max_interp_hours::Integer=3)
    long = vcat([read_file(joinpath(raw_dir, file_name(y, h))) for (y, h) in halves(first_year, last_year)]...)
    long = long[long.time .>= FIRST_HOUR, :]
    nrow(long) > 0 || throw(ArgumentError("no hours from $FIRST_HOUR in $first_year-$last_year"))
    long.load = [ismissing(x) || x <= 0 ? missing : x for x in long.load]
    nrow(unique(long, ["time", "zone"])) == nrow(long) || throw(ArgumentError("two rows for one zone and hour"))
    found = Set(long.zone)
    found == Set(ZONES) || throw(ArgumentError("no rows for zones $(sort(setdiff(ZONES, found)))"))
    out = complete_hours(wide(long, "load"; columns=ZONES))
    for z in ZONES
        out[!, z] = interpolate_inside!(screen(out[!, z]), max_interp_hours)
    end
    return out
end
end
