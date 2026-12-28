# The neighbors' EV load from EFS: EFS's hours on ACORN's calendar, and each region's increase in light-duty-vehicle
# load from 2018, from synthetic state files.

using CSV

const E = NYLoadModel

"""Write a state's EFS file: light-duty vehicles at `ldv(y, h)` MW and other load at `other` MW in each hour of 2018
and 2040."""
function ev_state_file(dir, state, ldv; other=1_000.0)
    path = joinpath(dir, "efs_$(lowercase(state)).csv")
    open(path, "w") do io
        println(io, "Year,LocalHourID,Sector,Subsector,LoadMW")
        for y in (2018, 2040), h in 1:8760
            println(io, "$y,$h,Transportation,light-duty vehicles,$(ldv(y, h))")
            println(io, "$y,$h,Industrial,other,$other")
        end
    end
    return path
end

@testset "neighbors' EV from EFS" begin
    eastern, central = "America/New_York", "America/Chicago"
    utc = E.standard_hours(2019)
    # each UTC hour on New York's or Chicago's clocks in 2019: daylight saving time from 10 March to 3 November, 2 am
    function clock(t, zone)
        standard = zone == eastern ? 5 : 6
        summer = DateTime(2019, 3, 10, 2 + standard) <= t < DateTime(2019, 11, 3, 1 + standard)
        c = t - Hour(standard - summer)
        return year(c) < 2019 ? c + Year(1) : c                 # wrapped
    end

    @testset "EFS's hours on the clocks of ACORN's calendar, by weekday" begin
        efs_time(e) = DateTime(2012, 1, 1) + Hour(e - 1)        # EFS's hours: 2012, 29 February included
        for (zone, behind) in ((eastern, 0), (central, 1))      # the vehicles' hours are Eastern Standard Time
            idx = E.efs_hours(zone)
            survey = efs_time.(idx) .+ Hour(behind)
            on_clock = clock.(utc, zone)
            @test length(idx) == 8760 && all(in(1:8760), idx)
            @test hour.(survey) == hour.(on_clock)
            @test dayofweek.(survey) == dayofweek.(on_clock)
            # within a week of the same date, wrapping at the ends of the year
            @test maximum(abs.(dayofyear.(survey) .- dayofyear.(on_clock))) <= 7
        end
        at(zone, t) = hour(efs_time(E.efs_hours(zone)[findfirst(==(t), utc)]))
        @test at(eastern, DateTime(2019, 1, 15, 22)) == 17      # 5 pm in New York
        @test at(eastern, DateTime(2019, 7, 15, 21)) == 17      # 5 pm in New York, an hour earlier in UTC
        @test at(central, DateTime(2019, 1, 15, 23)) == 16      # 5 pm in Chicago, EFS's hour before
        @test at(central, DateTime(2019, 7, 15, 22)) == 16
        @test [at(eastern, DateTime(2019, 3, 10, h)) for h in 6:7] == [1, 3]     # the clocks skip 2 am
        @test [at(eastern, DateTime(2019, 11, 3, h)) for h in 5:7] == [1, 1, 2]  # and repeat 1 am
        idx = E.efs_hours(eastern)
        @test idx[6] == 2 * 24 + 1                 # 1 January 2019, 00:00 EST (Tuesday): 3 January 2012
        @test idx[1] == 359 * 24 + 19 + 1          # 31 December 2018, 19:00 EST: as 31 December 2019, a Tuesday
        @test_throws ArgumentError E.efs_hours(eastern; calendar_year=2020)
    end

    dir = mktempdir()
    ramp(h) = (h - 1) % 24                                  # 0 to 23 MW over each local day
    paths = Dict("NY" => ev_state_file(dir, "NY", (y, h) -> y == 2018 ? 10.0 : 10.0 + 2ramp(h)),
                 "NJ" => ev_state_file(dir, "NJ", (y, h) -> y == 2018 ? 5.0 : 5.0 + ramp(h)),
                 "DE" => ev_state_file(dir, "DE", (y, h) -> y == 2018 ? 0.0 : 100.0),
                 "IL" => ev_state_file(dir, "IL", (y, h) -> y == 2018 ? 1.0 : 1.0 + ramp(h)))

    @testset "each state's increase, on its clocks" begin
        @test E.efs_ev_increase(E.read_efs(paths["NJ"]), 2040)[1:3] == [0.0, 1.0, 2.0]
        @test_throws ArgumentError E.efs_ev_increase(E.read_efs(paths["NJ"]), 2030)
        ev = E.neighbor_ev(paths, ["East" => ["NJ", "DE"], "West" => ["IL"]], 2040; pinned=["IESO"])
        @test names(ev.mw) == ["datetime", "East", "West"] && nrow(ev.mw) == 8760
        @test ev.mw.datetime == E.standard_hours(2019)
        ny_hour, chicago_hour = hour.(clock.(utc, eastern)), hour.(clock.(utc, central))
        @test ev.mw.East == 100.0 .+ ny_hour                 # NJ's ramp on Eastern clocks, plus DE's flat 100 MW
        @test ev.mw.West == mod.(chicago_hour .- 1, 24)      # Illinois on Central clocks, from EFS's hour before
        # IESO: New York's increase per MW of New York's mean 2018 load (1,010 MW)
        @test names(ev.per_unit) == ["datetime", "IESO"]
        @test ev.per_unit.IESO ≈ 2 .* ny_hour ./ 1_010
        @test_throws ArgumentError E.neighbor_ev(paths, ["East" => ["PA"]], 2040)            # no profiles
        @test_throws ArgumentError E.neighbor_ev(Dict("TX" => paths["IL"]), ["South" => ["TX"]], 2040)  # no time zone
    end

    @testset "neighbor_ev_<year>.csv beside the neighbors' load" begin
        ev = E.neighbor_ev(paths, ["East" => ["NJ", "DE"], "West" => ["IL"]], 2040; pinned=["IESO"])
        load_dir, out = mktempdir(), mktempdir()
        for (y, ieso) in ((2001, 2_000.0), (2002, 3_000.0))
            CSV.write(joinpath(load_dir, "neighbor_load_$y.csv"),
                      DataFrame(datetime=E.standard_hours(2019), West=1.0, IESO=ieso, East=1.0);
                      dateformat="yyyy-mm-dd HH:MM:SS")
        end
        summary = E.write_neighbor_ev(ev, load_dir, [2001, 2002], out; verbose=false)
        f = CSV.read(joinpath(out, "neighbor_ev_2002.csv"), DataFrame)
        @test names(f) == ["datetime", "West", "IESO", "East"]
        @test readline(joinpath(out, "neighbor_ev_2002.csv")) == "datetime,West,IESO,East"
        @test split(readlines(joinpath(out, "neighbor_ev_2002.csv"))[2], ",")[1] == "2019-01-01 00:00:00"
        @test f.East == ev.mw.East && f.West == ev.mw.West                  # the same every year
        @test f.IESO ≈ ev.per_unit.IESO .* 3_000                            # IESO's mean load in 2002
        @test CSV.read(joinpath(out, "neighbor_ev_2001.csv"), DataFrame).IESO ≈ ev.per_unit.IESO .* 2_000
        @test nrow(summary) == 6 && isfile(joinpath(out, "neighbor_ev_summary.csv"))
        @test summary[(summary.year .== 2001) .& (summary.region .== "East"), :twh][1] ≈ sum(ev.mw.East) / 1e6
        CSV.write(joinpath(load_dir, "neighbor_load_2003.csv"), DataFrame(datetime=E.standard_hours(2019), North=1.0))
        @test_throws ArgumentError E.write_neighbor_ev(ev, load_dir, [2003], out; verbose=false)
        @test_throws ArgumentError E.write_neighbor_ev(ev, load_dir, [2004], out; verbose=false)
    end
end
