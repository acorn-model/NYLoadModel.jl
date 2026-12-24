"""
PJM's and ISO-NE's hourly total load from FERC Form 714: download and preparation.

FERC Form 714 (Annual Electric Balancing Authority Area and Planning Area Report) includes each planning area's hourly
demand. FERC publishes the filings; Catalyst Cooperative's Public Utility Data Liberation project (PUDL) publishes their
hourly demand as one table, `out_ferc714__hourly_planning_area_demand`, under the Creative Commons Attribution 4.0
license, which requires attribution. `download` fetches that table from PUDL's release v2026.12.0 (161 MB), and
`prepare` takes one planning area's rows and their `demand_reported_mwh`: PJM's (FERC respondent 230, PJM
Interconnection, LLC) or ISO-NE's (respondent 185, ISO New England Inc.). PUDL converts each hour to UTC as Eastern
Standard Time, but the two planning areas give their hours in different ways, so `to_utc` reads each area's rows by its
own rules.

PJM. PUDL's hours are right through 2015, but from 2016 PJM's hours are in prevailing Eastern time, so in daylight
saving time PUDL's hours are one hour late: in July 2016 and July 2017 they match EIA-930's PJM demand, which EIA gives
in UTC, best when moved one hour earlier, and in January 2017 as they are. `prepare` therefore reads the 2016 and later
hours as prevailing Eastern time. On the day the clocks go forward, the row for 02:00, which prevailing time does not
have, is dropped. On the day they go back, the row for 01:00, which prevailing time has twice, is dropped, and the two
UTC hours it could belong to are interpolated. In January to May 2015 the monthly totals are 6% to 21% below the same
months of 2014 and 2016, and October 2015 is also low, so 2015 should not be used. From 2021, the first year PUDL reads
from FERC's XBRL filings, PJM's rows match EIA-930's PJM demand best when moved one hour earlier than `prepare` reads
them, in November to February and April to September of every year from 2021 to 2025. `prepare` does not correct this,
so PJM's hours from 2021 are one hour late. `prepare` does not apply PUDL's flags for imputation (below) to PJM's rows,
as when PJM's network was trained.

ISO-NE. ISO-NE's hours are in prevailing Eastern time in every year, 2006 to 2025: on weekdays in the three weeks before
and after each clock change, the load rises fastest in the row for the same clock hour on both sides of the change. That
row is 06:00 through 2020 and 07:00 from 2021. Through 2020 each row's time is the start of its hour: from July 2015 to
2020, PUDL's hours match EIA-930's ISO-NE demand best when moved one hour earlier in the months of daylight saving time
and as they are in the other months. On the day the clocks go forward, the row for 01:00 (hour ending 2) holds no hour
of its own (a filler row): it is the mean of the rows on either side of it, or 0 in 2007 and 2017. `prepare` drops it
and reads the row for 02:00 as the hour from 01:00 EST. On the day the clocks go back, the row for 01:00 is dropped, and
the two UTC hours it could belong to are interpolated.

From 2021, the first year PUDL reads from FERC's XBRL filings, the load rises fastest in the row for 07:00, one row
later than before, and each row's time is the end of its hour. PUDL's hours then match EIA-930's ISO-NE demand best
when moved one hour earlier in November to February and two hours earlier in March to May and in September and
October; in June to August, one and two hours fit about equally well. The filler row of the day the clocks go forward
is then the one for 02:00, which `prepare` drops, as for PJM.

Rows that PUDL flags for imputation (a value in `demand_imputed_pudl_mwh_imputation_code`, set where the reported value
is missing or anomalous) are read as missing for ISO-NE. From 2006 to 2025 these are four rows that `prepare` drops
anyway on the days the clocks change; the row for 02:00 on 6 November 2016, about 1.5 times the load of the hours around
it; and, on 15 January 2023, one of three hours in a row with the same value.
"""
module FERC714

using DataFrames, Dates, Downloads, Parquet2, TimeZones
using ..NYLoadModel: complete_hours

const PUDL_VERSION = "v2026.12.0"
const TABLE = "out_ferc714__hourly_planning_area_demand"
const URL = "https://s3.us-west-2.amazonaws.com/pudl.catalyst.coop/$PUDL_VERSION/$TABLE.parquet"
const PJM_RESPONDENT = 230           # respondent_id_ferc714_csv: PJM Interconnection, LLC
const ISONE_RESPONDENT = 185         # respondent_id_ferc714_csv: ISO New England Inc.
const PREVAILING_FROM = 2016         # PJM's first year whose hours are in prevailing Eastern time
const HOUR_ENDING_FROM = 2021        # ISO-NE's first year whose rows give the end of each hour
const EASTERN = "America/New_York"
const EST_OFFSET = Hour(5)
const FLAG = "demand_imputed_pudl_mwh_imputation_code"

"""Each planning area's FERC respondent (`respondent_id_ferc714_csv`) and whether its rows that PUDL flags for
imputation are read as missing."""
const RESPONDENTS = Dict("PJM" => (id=PJM_RESPONDENT, flagged_missing=false),
                         "ISONE" => (id=ISONE_RESPONDENT, flagged_missing=true))

file_name() = "$TABLE.parquet"

"""
    download(out_dir; verbose=true)

Download PUDL's table to `out_dir` (not downloaded again if it is already there), and return its path.
"""
function download(out_dir::AbstractString; verbose::Bool=true)
    mkpath(out_dir)
    p = joinpath(out_dir, file_name())
    if !isfile(p)
        verbose && println("downloading $(basename(p)) from PUDL $PUDL_VERSION")
        Downloads.download(URL, p * ".part")
        mv(p * ".part", p)
    end
    return p
end

"""UTC of an Eastern clock time read as prevailing time, or `missing` if prevailing time does not have it or has it
twice."""
function prevailing_utc(clock::DateTime, tz::TimeZone)
    readings = collect(TimeZones.interpret(clock, tz, TimeZones.Local))
    return length(readings) == 1 ? DateTime(astimezone(only(readings), tz"UTC")) : missing
end

"""Whether the clocks go forward on `d`: prevailing time has no 02:00 that day."""
clocks_go_forward(d::Date, tz::TimeZone) =
    isempty(collect(TimeZones.interpret(DateTime(d) + Hour(2), tz, TimeZones.Local)))

"""PJM: PUDL's time through 2015; from 2016, PUDL's clock time read as prevailing time."""
function pjm_utc(t::DateTime, tz::TimeZone)
    clock = t - EST_OFFSET
    return year(clock) >= PREVAILING_FROM ? prevailing_utc(clock, tz) : t
end

"""ISO-NE: PUDL's clock time read as prevailing time, as the start of the hour through 2020 (on the day the clocks go
forward, 01:00 is dropped and 02:00 is the hour from 01:00 EST) and as its end from 2021."""
function isone_utc(t::DateTime, tz::TimeZone)
    clock = t - EST_OFFSET
    if year(clock) >= HOUR_ENDING_FROM
        u = prevailing_utc(clock, tz)
        return u === missing ? missing : u - Hour(1)
    elseif hour(clock) in (1, 2) && clocks_go_forward(Date(clock), tz)
        return hour(clock) == 1 ? missing : t - Hour(1)
    end
    return prevailing_utc(clock, tz)
end

"""
    to_utc(pudl_utc, region="PJM")

UTC hour beginnings for a planning area's rows (`region`: "PJM" or "ISONE"), from PUDL's `datetime_utc`, which is the
clock time read as Eastern Standard Time. PJM's: PUDL's time through 2015; from 2016, the clock time (PUDL's UTC minus
5 hours) read instead as prevailing Eastern time. ISO-NE's: the clock time read as prevailing Eastern time, as the start
of the hour through 2020 and as its end from 2021. On the days the clocks change, the row that holds no hour of its own
(spring) and the row for the clock time that prevailing time has twice (fall) become `missing`.
"""
function to_utc(pudl_utc::AbstractVector{DateTime}, region::AbstractString="PJM")
    haskey(RESPONDENTS, region) || throw(ArgumentError("no FERC 714 respondent for $(repr(region))"))
    tz = TimeZone(EASTERN)
    f = region == "PJM" ? pjm_utc : isone_utc
    return map(t -> f(t, tz), pudl_utc)
end

"""
    prepare(raw_dir, first_year, last_year; region="PJM", max_interp_hours=3)

A planning area's hourly load (MW) in UTC: a `time` column (hour beginning) and one column, `region` ("PJM" or
"ISONE"). A load of 0 MW or less is treated as missing, and so, for ISO-NE, is a row that PUDL flags for imputation.
Inside the series, up to `max_interp_hours` hours of each gap are filled by linear interpolation (the first ones, if
the gap is longer); the rest stay missing (NaN).
"""
function prepare(raw_dir::AbstractString, first_year::Integer, last_year::Integer; region::AbstractString="PJM",
                 max_interp_hours::Integer=3)
    haskey(RESPONDENTS, region) || throw(ArgumentError("no FERC 714 respondent for $(repr(region))"))
    r = RESPONDENTS[region]
    ds = Parquet2.Dataset(joinpath(raw_dir, file_name()))
    df = DataFrame(ds; copycols=false)
    rows = findall(isequal(r.id), df.respondent_id_ferc714_csv)
    isempty(rows) && throw(ArgumentError("no rows for FERC respondent $(r.id) ($region)"))
    time = to_utc(DateTime.(df.datetime_utc[rows]), region)
    load = [ismissing(x) ? NaN : Float64(x) for x in df.demand_reported_mwh[rows]]
    if r.flagged_missing
        load[.!ismissing.(df[rows, FLAG])] .= NaN
    end
    keep = .!ismissing.(time)
    out = DataFrame("time" => DateTime.(time[keep]), region => load[keep])
    allunique(out.time) || throw(ArgumentError("$region's FERC 714 series has repeated hours"))
    sort!(out, "time")
    out = out[first_year .<= year.(out.time) .<= last_year, :]
    out[!, region] = [x > 0 ? x : NaN for x in out[!, region]]
    return complete_hours(out; max_interp_hours)
end

end
