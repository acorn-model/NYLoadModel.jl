# The command line: julia --project=. -m NYLoadModel <command> --help for each command's options.

"""Years from "1980-2019", "1983" or "1983,1999"."""
function years_arg(s::AbstractString)
    out = Int[]
    for part in split(s, ",")
        a, b = occursin("-", part) ? split(part, "-"; limit=2) : (part, part)
        append!(out, parse(Int, a):parse(Int, b))
    end
    return out
end

"""
    read_load(path) -> DataFrame

Read hourly load from a `.parquet` or `.csv` file, such as those of the `download-` commands.

# Arguments
- `path`: a file with one column of times and one column per zone, in MW. The times are the column `time`, or else the
  only column that isn't numeric. Those without an offset are taken as UTC.

# Returns
A table with `time` (UTC) first, then the zones.

# Example
```julia
load = NYLoadModel.read_load("data/nyiso/load.parquet")
```
"""
function read_load(path::AbstractString)
    df = read_table(path)
    tcols = "time" in names(df) ? ["time"] : [c for c in names(df) if !(eltype(df[!, c]) <: Union{Missing, Real})]
    length(tcols) == 1 || throw(ArgumentError("$path: expected one column of times, found $tcols"))
    rename!(df, only(tcols) => "time")
    df.time = utc.(df.time)
    return select(df, "time", Not("time"))
end

"""Levels from a number (one level in every zone) or a CSV file with columns zone and level."""
function read_levels(value::AbstractString)
    x = tryparse(Float64, value)
    x === nothing || return statewide(x)
    t = CSV.read(value, DataFrame; types=Dict(:zone => String))
    return Dict(zip(t.zone, Float64.(t.level)))
end

"""The EV fleet from a number (vehicles in all, split over zones as in the packaged fleet, `ev_fleet`) or a CSV file
with columns zone and vehicles."""
function read_fleet(value::AbstractString)
    x = tryparse(Float64, value)
    x === nothing || return scale_fleet(ev_fleet(), x)
    t = CSV.read(value, DataFrame; types=Dict(:zone => String))
    return Dict(zip(t.zone, Float64.(t.vehicles)))
end

"""
    parse_level_spec(s)

A component's level setting on the command line: a percentage such as "40%" (`Adoption`), or "efs" or
"efs:<factor>" (`RelativeToEFS`).
"""
function parse_level_spec(s::AbstractString)
    s = strip(s)
    endswith(s, "%") && return Adoption(parse(Float64, s[1:end-1]) / 100)
    s == "efs" && return RelativeToEFS(1.0)
    startswith(s, "efs:") && return RelativeToEFS(parse(Float64, s[5:end]))
    throw(ArgumentError("a level is a percentage such as 40%, or efs or efs:<factor>, not $(repr(s))"))
end

"""The settings for the command line. With `testing`, a parse error throws rather than exiting."""
function cli_settings(; testing::Bool=false)
    kw = testing ? (; exc_handler=ArgParse.debug_handler, exit_after_help=false) : (;)
    s = ArgParseSettings(; prog="julia --project=. -m NYLoadModel",
                         description="Hourly load for New York's 11 NYISO zones from weather.", kw...)
    @add_arg_table! s begin
        "download-nyiso"
            help = "download NYISO palIntegrated zips and write hourly UTC zonal load"
            action = :command
        "download-ieso"
            help = "download IESO demand reports and write hourly UTC load"
            action = :command
        "download-pjm"
            help = "download PJM's metered load from Data Miner and write hourly UTC load by transmission zone " *
                   "(needs PJM_DATAMINER_KEY; PJM's terms allow internal use only)"
            action = :command
        "download-ferc714"
            help = "download PUDL's FERC Form 714 hourly demand table and write PJM's or ISO-NE's hourly UTC " *
                   "total load (public data)"
            action = :command
        "download-eia930"
            help = "download EIA-930's half-year subregion files and write PJM's hourly UTC load by transmission " *
                   "zone (public data)"
            action = :command
        "neighbor-temperature"
            help = "average a file of TGW cell temperatures (from scripts/tgw/extract_tgw_cells.jl) into the " *
                   "temperature of every zone in neighbor_weights.csv"
            action = :command
        "download-stock"
            help = "download NREL NYISO aggregates for one or more upgrades"
            action = :command
        "county-increase"
            help = "add or replace one upgrade's rows in a county table (such as src/data/county_increase.csv), " *
                   "computed from NREL's New York annual results"
            action = :command
        "train-baseline"
            help = "train the baseline network"
            action = :command
        "train-buildings"
            help = "train the residential or commercial network"
            action = :command
        "calibrate"
            help = "electrification levels that meet target annual increments"
            action = :command
        "download-efs"
            help = "download one scenario of NREL's Electrification Futures Study load profiles and keep the rows " *
                   "of one or more states"
            action = :command
        "levels"
            help = "ACORN's load_scaling levels (base, res, com, ev): from a target load series (--target), or " *
                   "for each component relative to EFS or as a percentage (of full adoption for res and com, of " *
                   "the EV series' fleet for ev)"
            action = :command
        "ev-profiles"
            help = "the hourly EV charging profile (kW by hour, day type and temperature) from EVI-Pro Lite's " *
                   "15-minute files, as in src/data/ev_profiles.csv"
            action = :command
        "build"
            help = "write sienna_ny load series and configs for weather years"
            action = :command
        "train-region"
            help = "train a neighboring region's network (ISONE, IESO, PJM, PJM_East or PJM_Rest) on its total " *
                   "load and the population-weighted temperature of its zones"
            action = :command
        "pjm-share"
            help = "fit PJM_East's share of PJM's load on EIA-930's subregions, to split the PJM network's total " *
                   "(region-series --pjm-share)"
            action = :command
        "region-series"
            help = "write the neighboring regions' load series for weather years, one file a year"
            action = :command
    end
    for (cmd, dir, years_help) in [("download-nyiso", "--zip-dir", "e.g. 2002-2019"),
                                   ("download-ieso", "--raw-dir", "e.g. 2002-2019"),
                                   ("download-pjm", "--raw-dir", "e.g. 2002-2019"),
                                   ("download-ferc714", "--raw-dir",
                                    "e.g. 2006-2019; the PJM network trains on 2014 and 2016-2019, ISO-NE's on " *
                                    "2006-2019"),
                                   ("download-eia930", "--raw-dir",
                                    "e.g. 2018-2026; the files start in July 2018, PJM's usable hours on 18 " *
                                    "September 2018")]
        add_arg_table!(s[cmd],
                       "--years", Dict(:required => true, :help => years_help),
                       dir, Dict(:required => true),
                       "--out", Dict(:required => true, :help => "hourly load, .parquet or .csv"))
    end
    add_arg_table!(s["download-ieso"], "--kind",
                   Dict(:default => "ontario", :range_tester => in(keys(IESO.URLS)),
                        :help => "ontario: Ontario Demand (from 2002); zonal: the ten zones (from 2003)"))
    add_arg_table!(s["download-ferc714"], "--region",
                   Dict(:default => "PJM", :range_tester => in(keys(FERC714.RESPONDENTS)),
                        :help => "PJM or ISONE: the planning area whose total load is written"))
    add_arg_table!(s["download-pjm"], "--pause",
                   Dict(:arg_type => Float64, :default => 10.0, :help => "seconds between requests to PJM"))
    @add_arg_table! s["neighbor-temperature"] begin
        "--cells"
            required = true
            help = "cell temperatures, .parquet"
        "--out"
            required = true
            help = "zone temperatures, .parquet"
    end
    @add_arg_table! s["download-stock"] begin
        "--stock"
            required = true
            range_tester = in(keys(RELEASES))
            help = "resstock or comstock"
        "--upgrade"
            help = "an upgrade, or several joined by commas, such as 1,8, whose increases are summed; list only " *
                   "upgrades that apply to different buildings (default: resstock 1, comstock 1,8)"
        "--cache-dir"
            required = true
    end
    @add_arg_table! s["county-increase"] begin
        "--stock"
            required = true
            range_tester = in(keys(RELEASES))
            help = "resstock or comstock"
        "--upgrade"
            arg_type = Int
            required = true
        "--cache-dir"
            required = true
            help = "where the annual results are downloaded (<cache-dir>/<stock>/annual/)"
        "--table"
            required = true
            help = "the county table to update"
    end
    @add_arg_table! s["train-baseline"] begin
        "--load"
            required = true
            help = "hourly load by zone, from download-nyiso"
        "--temperature"
            required = true
            help = "zonal temperature (acorn-julia's zonal_T2C_*.csv)"
        "--years"
            help = "training years (default: all with both load and temperature)"
        "--seeds"
            arg_type = Int
            default = length(SEEDS)
            help = "number of networks, trained from seeds 0, 1, ..."
        "--out"
            required = true
            help = "model file (.network.json)"
    end
    @add_arg_table! s["train-buildings"] begin
        "--stock"
            required = true
            range_tester = in(keys(RELEASES))
            help = "resstock or comstock"
        "--upgrade"
            help = "an upgrade, or several joined by commas, such as 1,8, whose increases are summed; list only " *
                   "upgrades that apply to different buildings (default: resstock 1, comstock 1,8)"
        "--cache-dir"
            required = true
            help = "where download-stock put the aggregates"
        "--temperature"
            required = true
            help = "zonal temperature covering 2018"
        "--seeds"
            arg_type = Int
            default = length(SEEDS)
            help = "number of networks, trained from seeds 0, 1, ..."
        "--out"
            required = true
            help = "model file (.network.json)"
    end
    @add_arg_table! s["calibrate"] begin
        "--model"
            required = true
            help = "a building model (.network.json)"
        "--temperature"
            required = true
        "--year"
            arg_type = Int
            required = true
            help = "weather year of the targets (EFS: 2012)"
        "--target-twh"
            required = true
            help = "statewide TWh, or a CSV file with columns zone and twh"
        "--out"
            required = true
            help = "CSV file of zone and level"
    end
    @add_arg_table! s["download-efs"] begin
        "--electrification"
            default = "High"
            range_tester = in(EFS_ELECTRIFICATION)
            help = "Reference, Medium or High"
        "--technology"
            default = "Moderate"
            range_tester = in(EFS_TECHNOLOGY)
            help = "Slow, Moderate or Rapid"
        "--state"
            default = "NY"
            help = "a state's postal code, or several separated by commas (written in one pass through the zip)"
        "--dir"
            required = true
            help = "where the zip and the states' rows are written"
    end
    @add_arg_table! s["levels"] begin
        "--target"
            help = "hourly target load (MW), a CSV file such as a GenX case's Demand_data.csv"
        "--target-columns"
            help = "the target's columns to sum, joined by commas (New York's zones)"
        "--ev-twh"
            arg_type = Float64
            help = "with --target, the EV component's annual energy (TWh, in the weather year), for a target " *
                   "whose EV load is not EFS's; the other components share the rest of the target as EFS splits it"
        "--weather-year"
            arg_type = Int
            default = EFS_WEATHER_YEAR
            help = "weather year of the target; levels relative to EFS use EFS's, 2012"
        "--efs"
            help = "one state's EFS profiles, from download-efs"
        "--efs-year"
            arg_type = Int
            help = "EFS model year (2020, 2024, 2030, 2040 or 2050)"
        "--res"
            help = "residential level: a percentage of full adoption such as 40%, or efs or efs:<factor> " *
                   "(default efs when --efs is given)"
        "--com"
            help = "commercial level, as --res"
        "--ev"
            help = "EV level: a percentage of the fleet the EV series is for, such as 240% for 2.4 times that " *
                   "fleet, or efs or efs:<factor> (default efs when --efs is given)"
        "--base"
            help = "baseline level: a number, or efs (EFS's growth in every other end use; the default when " *
                   "--efs is given, otherwise 1)"
        "--scale"
            arg_type = Float64
            help = "factor on EFS's energy (default: the baseline's energy in 2012 weather over EFS's 2018 total)"
        "--temperature"
            help = "zonal temperature covering the weather year"
        "--baseline-model"
        "--resstock-model"
        "--comstock-model"
        "--ev-series"
            help = "hourly EV load at a level of 1, for the fleet the series was built for: a CSV file with " *
                   "zone columns (ACORN's load_ev_<year>.csv)"
        "--out"
            required = true
            help = "levels as a JSON object with keys base, res, com and ev"
    end
    @add_arg_table! s["ev-profiles"] begin
        "--dir"
            required = true
            help = "folder of EVI-Pro Lite profiles, <fleet size>_<mean daily miles>_<temperature>_.csv"
        "--fleet-size"
            arg_type = Int
            default = EV_PROFILE_FLEET
            help = "the fleet size in the file names; the table is written per 100,000 vehicles"
        "--mean-dvmt"
            arg_type = Int
            default = EV_PROFILE_DVMT
            help = "mean daily vehicle miles traveled"
        "--out"
            required = true
            help = "hourly profile (kW per 100,000 vehicles), .csv"
    end
    @add_arg_table! s["build"] begin
        "--temperature"
            required = true
        "--years"
            required = true
            help = "e.g. 1981-2019, or all: every year the temperature file covers completely"
        "--series-dir"
            required = true
            help = "sienna_ny TIMESERIES_DIR"
        "--config-dir"
            help = "sienna_ny <run>/config/load (configs are written only if given)"
        "--baseline-model"
            help = "a baseline model (.network.json)"
        "--resstock-model"
            help = "a ResStock model (.network.json)"
        "--comstock-model"
            help = "a ComStock model (.network.json)"
        "--resstock-level"
            default = "0"
            help = "a number, or a CSV file with columns zone and level"
        "--comstock-level"
            default = "0"
        "--ev"
            action = :store_true
            help = "also write the EV series, load_ev_<year>.csv (EVI-Pro Lite's charging curves, src/ev.jl)"
        "--ev-profiles"
            help = "with --ev: an hourly profile in kW per 100,000 vehicles (from ev-profiles), in place of the " *
                   "packaged src/data/ev_profiles.csv"
        "--ev-fleet"
            help = "with --ev: vehicles in all, split over zones as in src/data/ev_fleet.csv, or a CSV file with " *
                   "columns zone and vehicles (default: the packaged fleet, 3,000,000 vehicles)"
        "--ev-basis"
            default = "trailing24"
            range_tester = in(string.(EV_BASES))
            help = "with --ev: the temperature of each hour's charging curve: the mean of the hour and the 23 " *
                   "before it (trailing24), the hour's own (hourly, as in acorn-julia's notebook), or the mean of " *
                   "its local standard-time day (local_day)"
        "--ev-extrapolation"
            default = "linear"
            range_tester = in(string.(EV_EXTRAPOLATIONS))
            help = "with --ev: beyond -20 and 40 °C, extend the curves linearly (linear) or hold their end values " *
                   "(clamp)"
        "--calendar-year"
            default = string(SIENNA_YEAR)
            help = "year whose days of week, holidays and, with --ev, clock changes are used; 'own' for each " *
                   "weather year's own"
        "--baseline-year"
            arg_type = Int
            help = "baseline network's year input (default: last training year)"
    end
    @add_arg_table! s["train-region"] begin
        "--region"
            required = true
            range_tester = in(keys(REGIONS))
            help = "ISONE, IESO, PJM, PJM_East or PJM_Rest"
        "--load"
            required = true
            help = "hourly load from download-ferc714 (PJM, or ISONE with --region ISONE), download-ieso " *
                   "--kind ontario (IESO) or download-eia930 (PJM_East, PJM_Rest)"
        "--temperature"
            required = true
            help = "zone temperatures from neighbor-temperature (T2_zones_<experiment>.parquet)"
        "--years"
            help = "training years (default: ISONE 2006-2019, IESO 2003-2019, PJM 2014,2016-2019, PJM_East and " *
                   "PJM_Rest 2018-2019)"
        "--seeds"
            arg_type = Int
            default = length(SEEDS)
            help = "number of networks, trained from seeds 0, 1, ..."
        "--out"
            required = true
            help = "model file (.network.json)"
    end
    @add_arg_table! s["pjm-share"] begin
        "--load"
            required = true
            help = "PJM's load by transmission zone, from download-eia930"
        "--until"
            help = "the first day not used, such as 2026-07-01 (default: use every hour)"
        "--temperature"
            help = "zone temperatures (T2_zones_historical_1980_2019.parquet); if given, the share also has a " *
                   "temperature term (--term)"
        "--term"
            default = "cooling"
            range_tester = in(("cooling", "season"))
            help = "the temperature term: cooling (PJM_East's and PJM_Rest's cooling degrees above --cooling-base, " *
                   "with one coefficient each for the whole year) or season (PJM_East's temperature minus " *
                   "PJM_Rest's, a coefficient for each season); the default is cooling"
        "--cooling-base"
            arg_type = Float64
            default = COOLING_BASE
            help = "base temperature (°C) of the cooling degrees"
        "--year"
            arg_type = Int
            default = maximum(REGIONS["PJM"].years)
            help = "the year whose level of the share is used: the PJM network's year input"
        "--out"
            required = true
            help = "share model (.json)"
    end
    @add_arg_table! s["region-series"] begin
        "--temperature"
            required = true
            help = "zone temperatures from neighbor-temperature (T2_zones_<experiment>.parquet)"
        "--model"
            nargs = '+'
            required = true
            help = "one or more region networks (.network.json), whose columns are written in this order"
        "--years"
            required = true
            help = "e.g. 1982-2019, or all: every year the temperature file covers completely"
        "--out-dir"
            required = true
            help = "folder for neighbor_load_<year>.csv"
        "--calendar-year"
            default = string(SIENNA_YEAR)
            help = "year whose days of week and holidays are used; 'own' for each weather year's own"
        "--network-year"
            arg_type = Int
            help = "the networks' year input (default: each network's last training year)"
        "--pjm-share"
            help = "a share model from pjm-share: the PJM network's column is split into PJM_East and PJM_Rest"
    end
    return s
end

thousands(n::Integer) = replace(string(n), r"(?<=\d)(?=(\d{3})+$)" => ",")

"""
    run_command(args; testing=false) -> Int

Run a command from Julia, as `julia --project=. -m NYLoadModel <command>` does in the shell.

# Arguments
- `args`: the command and its options, as a vector of strings (docs/commands.md).
- `testing`: throw an error for a wrong option instead of leaving Julia.

# Returns
0 if the command finishes.

# Example
```julia
NYLoadModel.run_command(["levels", "--res", "40%", "--com", "25%", "--ev", "60%", "--out", "data/levels.json"])
```
"""
function run_command(args::AbstractVector{<:AbstractString}; testing::Bool=false)
    parsed = parse_args(args, cli_settings(; testing))
    parsed === nothing && return 0                   # --help, when testing
    cmd = parsed["%COMMAND%"]
    a = parsed[cmd]
    if startswith(cmd, "download-") && !(cmd in ("download-stock", "download-efs"))
        first_year, last_year = extrema(years_arg(a["years"]))
        if cmd == "download-nyiso"
            NYISO.download(first_year, last_year, a["zip-dir"])
            load = NYISO.prepare(a["zip-dir"], first_year, last_year)
        elseif cmd == "download-ieso"
            IESO.download(a["kind"], first_year, last_year, a["raw-dir"])
            load = IESO.prepare(a["raw-dir"], first_year, last_year; kind=a["kind"])
        elseif cmd == "download-ferc714"
            FERC714.download(a["raw-dir"])
            load = FERC714.prepare(a["raw-dir"], first_year, last_year; region=a["region"])
        elseif cmd == "download-eia930"
            EIA930.download(first_year, last_year, a["raw-dir"])
            load = EIA930.prepare(a["raw-dir"], first_year, last_year)
        else
            PJM.download(first_year, last_year, a["raw-dir"]; pause=a["pause"])
            load = PJM.prepare(a["raw-dir"], first_year, last_year)
        end
        write_table(a["out"], load)
        nan_hours = join(["$c $(count(isnan, load[!, c]))" for c in names(load) if c != "time"], ", ")
        println("$(a["out"]): $(thousands(nrow(load))) hours; missing hours by zone: $nan_hours")
    elseif cmd == "neighbor-temperature"
        zones = zone_temperature(read_table(a["cells"]), read_neighbor_weights())
        for c in names(zones)
            c == "time" || (zones[!, c] = Float32.(zones[!, c]))
        end
        write_table(a["out"], zones)
        println("$(a["out"]): $(thousands(nrow(zones))) hours, $(ncol(zones) - 1) zones")
    elseif cmd == "download-stock"
        upgrade = upgrade_list(a["stock"], a["upgrade"])
        paths = download_aggregates(a["stock"], upgrade, a["cache-dir"])
        println("$(length(paths)) files in $(join(unique(dirname.(paths)), ", "))")
    elseif cmd == "county-increase"
        stock, upgrade = a["stock"], a["upgrade"]
        baseline = stock == "comstock" ? download_annual(stock, 0, a["cache-dir"]) : nothing
        t = county_increase(stock, download_annual(stock, upgrade, a["cache-dir"]); baseline_file=baseline)
        update_county_table(a["table"], stock, upgrade, t)
        twh = round(sum(t.annual_mwh) / 1e6; digits=3)
        println("$(a["table"]): $(nrow(t)) counties for $stock upgrade $upgrade, $twh TWh a year")
    elseif cmd == "train-baseline"
        m = fit_baseline(read_load(a["load"]), read_zonal_temperature(a["temperature"]);
                         years=a["years"] === nothing ? nothing : years_arg(a["years"]), seeds=0:(a["seeds"] - 1))
        save_model(a["out"], m)
        println("wrote $(a["out"])")
    elseif cmd == "train-buildings"
        upgrade = upgrade_list(a["stock"], a["upgrade"])
        paths = download_aggregates(a["stock"], upgrade, a["cache-dir"])
        m = fit_sector(a["stock"], upgrade, read_increase(paths), read_zonal_temperature(a["temperature"]),
                       zone_target(a["stock"], upgrade); target_months=target_months(a["stock"]),
                       seeds=0:(a["seeds"] - 1))
        save_model(a["out"], m)
        println("wrote $(a["out"])")
    elseif cmd == "calibrate"
        full = predict(load_model(a["model"]), read_zonal_temperature(a["temperature"]);
                       times=standard_hours(a["year"]))
        x = tryparse(Float64, a["target-twh"])
        target = x !== nothing ? x : let t = CSV.read(a["target-twh"], DataFrame; types=Dict(:zone => String))
            Dict(zip(t.zone, Float64.(t.twh)))
        end
        lev = calibrate_levels(full, target)
        table = DataFrame(zone=ZONES, level=[lev[z] for z in ZONES])
        write_table(a["out"], table)
        show(stdout, MIME("text/plain"), transform(table, "level" => (l -> round.(l; digits=4)) => "level");
             summary=false, eltypes=false)
        println()
    elseif cmd == "download-efs"
        states = String.(strip.(split(a["state"], ",")))
        paths = download_efs(a["electrification"], a["technology"], a["dir"]; state=states)
        foreach(s -> println("wrote $(paths[s])"), states)
    elseif cmd == "levels"
        run_levels(a)
    elseif cmd == "ev-profiles"
        t = read_ev_profiles(a["dir"]; fleet_size=a["fleet-size"], mean_dvmt=a["mean-dvmt"])
        t.load_kw .*= EV_PROFILE_FLEET / a["fleet-size"]          # kW per 100,000 vehicles, as ev_curves reads it
        write_ev_profiles(a["out"], t)
        println("wrote $(a["out"]): $(nrow(t)) rows")
    elseif cmd == "build"
        !a["ev"] && (a["ev-profiles"] !== nothing || a["ev-fleet"] !== nothing) &&
            throw(ArgumentError("--ev-profiles and --ev-fleet apply only with --ev"))
        !a["ev"] && (a["ev-basis"] != "trailing24" || a["ev-extrapolation"] != "linear") &&
            throw(ArgumentError("--ev-basis and --ev-extrapolation apply only with --ev"))
        ev = !a["ev"] ? nothing :
             EVModel(a["ev-profiles"] === nothing ? ev_curves() : ev_curves(CSV.read(a["ev-profiles"], DataFrame)),
                     a["ev-fleet"] === nothing ? ev_fleet() : read_fleet(a["ev-fleet"]);
                     basis=Symbol(a["ev-basis"]), extrapolation=Symbol(a["ev-extrapolation"]))
        sectors, sector_levels = Dict{String, SectorModel}(), Dict{String, Any}()
        for name in ("resstock", "comstock")
            path = a["$name-model"]
            if path !== nothing
                sectors[name] = load_model(path)
                sector_levels[name] = read_levels(a["$name-level"])
            end
        end
        summary = build(a["temperature"], a["years"] == "all" ? nothing : years_arg(a["years"]), a["series-dir"]; config_dir=a["config-dir"],
                        baseline=a["baseline-model"] === nothing ? nothing : load_model(a["baseline-model"]),
                        sectors, sector_levels, ev,
                        calendar_year=a["calendar-year"] == "own" ? nothing : parse(Int, a["calendar-year"]),
                        baseline_year=a["baseline-year"])
        stats = combine(groupby(summary, "component"; sort=false), nrow => "years",
                        "twh" => (x -> round(mean(x); digits=1)) => "twh_mean",
                        "twh" => (x -> round(minimum(x); digits=1)) => "twh_min",
                        "twh" => (x -> round(maximum(x); digits=1)) => "twh_max",
                        "peak_mw" => (x -> round(mean(x); digits=0)) => "peak_mw_mean",
                        "peak_mw" => (x -> round(maximum(x); digits=0)) => "peak_mw_max")
        show(stdout, MIME("text/plain"), stats; summary=false, eltypes=false)
        println()
    elseif cmd == "train-region"
        m = fit_region(read_load(a["load"]), read_zone_temperatures(a["temperature"]), a["region"];
                       years=a["years"] === nothing ? nothing : years_arg(a["years"]), seeds=0:(a["seeds"] - 1))
        save_model(a["out"], m)
        println("wrote $(a["out"])")
    elseif cmd == "pjm-share"
        load = read_load(a["load"])
        a["until"] === nothing || (load = load[load.time .< DateTime(Date(a["until"])), :])
        temp = a["temperature"] === nothing ? nothing : read_zone_temperatures(a["temperature"])
        m = fit_share(load; zone_temp=temp, term=a["term"], cooling_base=a["cooling-base"], year=a["year"])
        save_share(a["out"], m)
        println("$(a["out"]): $(thousands(m.info["hours"])) hours, $(m.info["first_hour"]) to " *
                "$(m.info["last_hour"]); PJM_East's share in $(m.year) " *
                "$(round(100 * m.info["annual_share"][string(m.year)]; digits=2))%; temperature term: $(m.term)")
    elseif cmd == "region-series"
        models = BaselineModel[load_model(p) for p in a["model"]]
        summary = write_region_series(models, read_zone_temperatures(a["temperature"]),
                                      a["years"] == "all" ? nothing : years_arg(a["years"]), a["out-dir"];
                                      calendar_year=a["calendar-year"] == "own" ? nothing :
                                                    parse(Int, a["calendar-year"]),
                                      year=a["network-year"],
                                      share=a["pjm-share"] === nothing ? nothing : load_share(a["pjm-share"]))
        stats = combine(groupby(summary, "region"; sort=false), nrow => "years",
                        "twh" => (x -> round(mean(x); digits=1)) => "twh_mean",
                        "twh" => (x -> round(minimum(x); digits=1)) => "twh_min",
                        "twh" => (x -> round(maximum(x); digits=1)) => "twh_max",
                        "peak_mw" => (x -> round(mean(x); digits=0)) => "peak_mw_mean",
                        "peak_mw" => (x -> round(maximum(x); digits=0)) => "peak_mw_max")
        show(stdout, MIME("text/plain"), stats; summary=false, eltypes=false)
        println()
    end
    return 0
end

(@main)(args) = run_command(args)

"""The `levels` command."""
function run_levels(a)
    a["efs"] !== nothing && a["efs-year"] === nothing && throw(ArgumentError("--efs needs --efs-year"))
    growth = a["efs"] === nothing ? nothing : efs_growth(read_efs(a["efs"]), a["efs-year"])
    given = Dict(c => a[c] === nothing ? nothing : parse_level_spec(a[c]) for c in ("res", "com", "ev"))
    target = a["target"] !== nothing
    target && any(!isnothing, values(given)) &&
        throw(ArgumentError("--res, --com and --ev do not apply with --target, which sets every level"))
    !target && a["ev-twh"] !== nothing && throw(ArgumentError("--ev-twh applies only with --target"))
    if !target
        for (c, v) in given
            v === nothing || continue
            growth === nothing && throw(ArgumentError("give --$c, or --efs and --efs-year"))
            given[c] = RelativeToEFS(1.0)
        end
    end
    base = a["base"] in (nothing, "efs") ? nothing : parse(Float64, a["base"])
    efs_based = any(v -> v isa RelativeToEFS, values(given)) || (base === nothing && growth !== nothing)
    full = nothing
    if target || efs_based
        !target && a["weather-year"] != EFS_WEATHER_YEAR &&
            throw(ArgumentError("levels relative to EFS are set in EFS's weather year, $EFS_WEATHER_YEAR"))
        a["temperature"] === nothing && throw(ArgumentError("--temperature is needed"))
        load(k) = a[k] === nothing ? nothing : load_model(a[k])
        ev = a["ev-series"] === nothing ? nothing : CSV.read(a["ev-series"], DataFrame)
        full = full_adoption_series(read_zonal_temperature(a["temperature"]), a["weather-year"];
                                    baseline=load("baseline-model"), resstock=load("resstock-model"),
                                    comstock=load("comstock-model"), ev)
    end
    r = if target
        growth === nothing && throw(ArgumentError("--target needs --efs and --efs-year, to split it by end use"))
        a["target-columns"] === nothing && throw(ArgumentError("--target needs --target-columns"))
        t = CSV.read(a["target"], DataFrame)
        cols = String.(strip.(split(a["target-columns"], ",")))
        fixed = a["ev-twh"] === nothing ? Dict{String, Float64}() : Dict("ev" => a["ev-twh"])
        target_levels(vec(sum(Matrix{Float64}(t[!, cols]); dims=2)), full, growth; fixed_twh=fixed)
    else
        scenario_levels(; res=given["res"], com=given["com"], ev=given["ev"], base, full, growth, scale=a["scale"])
    end
    write_levels_json(a["out"], r.levels)
    println("levels: " * join(["$k $(round(r.levels[k]; digits=4))" for k in LEVEL_KEYS], ", ") *
            (r.scale === nothing ? "" : "; EFS scaled by $(round(r.scale; digits=4))"))
    if r.table !== nothing
        show(stdout, MIME("text/plain"), r.table; summary=false, eltypes=false)
        println()
    end
    println("wrote $(a["out"])")
end
