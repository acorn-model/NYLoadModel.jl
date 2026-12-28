# The EV charging model (src/ev.jl): reading EVI-Pro Lite's profiles, the curves, and the series.
using CSV, DataFrames, Dates, Statistics, Test
using NYLoadModel
const E = NYLoadModel

"""Write EVI-Pro Lite-style files for two charging types: at temperature T, step s (0-95) of day type w carries
`kw(T, s, w, type)`."""
function write_ev_files(dir; temps=E.EV_TEMPERATURES, fleet=100_000, dvmt=25, kw)
    for T in temps
        rows = DataFrame(datetime=String[], load_kW=Float64[], load_type=String[], is_week_day=Bool[],
                         fleet_size=Int[], mean_dvmt=Int[], temp_c=Int[])
        for w in (true, false), type in ("home_l2", "work_l2"), s in 0:95
            stamp = Dates.format(DateTime(2018, 1, 1) + Minute(15s), "yyyy-mm-dd HH:MM:SS")
            push!(rows, (stamp, kw(T, s, w, type), type, w, fleet, dvmt, round(Int, T)))
        end
        CSV.write(joinpath(dir, E.ev_profile_name(fleet, dvmt, T)), hcat(DataFrame(Column1=0:(nrow(rows) - 1)), rows))
    end
    return dir
end

# a curve's value at the knots, and its derivatives on either side of a point
deriv(f, t; h=1e-6) = (f(t + h) - f(t - h)) / 2h

@testset "EV model" begin
    @testset "hourly profile: summed over types, averaged over the hour's four steps" begin
        # the four steps of hour h carry h + 1, h + 2, h + 3 and h + 4 kW per type, so the hour's mean is
        # 2 * (h + 2.5) kW for the two types; summing the steps (04_EV's error) would give four times that
        dir = write_ev_files(mktempdir(); kw=(T, s, w, type) -> (s ÷ 4) + (s % 4) + 1 + (w ? 0.0 : 100.0) + T)
        t = E.read_ev_profiles(dir)
        @test nrow(t) == 24 * 2 * 7
        for r in eachrow(t)
            @test r.load_kw ≈ 2 * (r.hour + 2.5 + (r.day_type == "weekday" ? 0 : 100) + r.temp_c)
        end
        # the packaged table: the notebook's hour 19, weekday, -20 °C (its sum over the four steps is 460,446 kW)
        p = E.ev_profiles()
        @test nrow(p) == 336
        @test only(p.load_kw[(p.hour .== 19) .& (p.day_type .== "weekday") .& (p.temp_c .== -20)]) ≈ 115111.455
        # a file whose contents disagree with its name, and a missing file
        bad = write_ev_files(mktempdir(); kw=(T, s, w, type) -> 1.0, fleet=1000)
        mv(joinpath(bad, E.ev_profile_name(1000, 25, 0)), joinpath(bad, E.ev_profile_name(100_000, 25, 0)))
        @test_throws ArgumentError E.read_ev_profiles(bad; fleet_size=1000)
        @test_throws ArgumentError E.read_ev_profiles(bad)
        # the table round trips through write_ev_profiles
        back = CSV.read(E.write_ev_profiles(joinpath(dir, "out", "p.csv"), t), DataFrame)
        @test back.load_kw ≈ t.load_kw && back.hour == t.hour
    end

    @testset "natural cubic spline" begin
        x = [-20.0, -10, 0, 10, 20, 30, 40]
        y = [5.0, 3, 2.5, 2, 1, 1.5, 4]
        m = E.natural_spline(x, y)
        f(t) = E.spline_value(x, y, m, t)
        @test f.(x) ≈ y
        @test m[1] == 0 && m[end] == 0
        for k in 2:6                       # first and second derivatives continuous at the inner knots
            @test isapprox(deriv(f, x[k] - 1e-4), deriv(f, x[k] + 1e-4); atol=1e-3)
            @test isapprox(deriv(t -> deriv(f, t; h=1e-4), x[k] - 1e-3; h=1e-4),
                           deriv(t -> deriv(f, t; h=1e-4), x[k] + 1e-3; h=1e-4); atol=1e-2)
        end
        # a line is its own natural spline
        @test E.natural_spline(x, 2 .* x .+ 1) ≈ zeros(7) atol = 1e-12
        @test E.spline_value(x, 2 .* x .+ 1, zeros(7), 13.0) ≈ 27
        # the curves pass through the profile at its temperatures
        c = E.ev_curves()
        p = E.ev_profiles()
        for r in eachrow(p[1:17:end, :])
            @test E.ev_curve(c, r.hour, r.day_type == "weekday", r.temp_c) ≈ r.load_kw
        end
    end

    @testset "linear extrapolation beyond -20 and 40 °C, or a clamp" begin
        c = E.ev_curves()
        for (h, w) in ((19, true), (3, false))
            y(T) = E.ev_curve(c, h, w, T)
            @test y(-30) ≈ y(-20) + (y(-20) - y(-10))          # the secant through -20 and -10, extended
            @test y(-38) ≈ y(-20) + 1.8 * (y(-20) - y(-10))
            @test y(50) ≈ y(40) + (y(40) - y(30))
            @test E.ev_curve(c, h, w, -38; extrapolation=:clamp) == y(-20)
            @test E.ev_curve(c, h, w, 45; extrapolation=:clamp) == y(40)
            @test E.ev_curve(c, h, w, 12.5; extrapolation=:clamp) == y(12.5)
        end
        @test E.ev_curve(c, 19, true, -38) > E.ev_curve(c, 19, true, -20)   # colder still raises the load
        @test_throws ArgumentError E.ev_curve(c, 19, true, 0; extrapolation=:none)
        @test_throws ArgumentError E.EVModel(; basis=:weekly)
        @test_throws ArgumentError E.EVModel(; extrapolation=:cubic)
    end

    @testset "series: clock time on the 2019 calendar, zonal fleet" begin
        c = E.ev_curves()
        temp = synthetic_temperature(2014:2015)
        m = E.EVModel(c, Dict("A" => 200_000.0, "J" => 50_000.0); basis=:hourly)
        @test E.EVModel().basis == :trailing24 && E.EVModel().extrapolation == :linear       # the defaults
        times = E.standard_hours(2015)
        s = E.predict(m, temp; times, calendar_year=2019)
        @test names(s) == ["time", "A", "J"]
        # 00:00 UTC on 1 January is 19:00 EST on Monday 31 December 2018 in the 2019 calendar, a weekday; in 2015's
        # own calendar it is Wednesday 31 December 2014
        T1 = temp.A[findfirst(==(times[1]), temp.time)]
        @test s.A[1] ≈ E.ev_curve(c, 19, true, T1) * 2 / 1000
        # 2019-01-05 is a Saturday: 05:00 UTC on 5 January is 00:00 EST, the weekend's hour 0
        k = findfirst(==(DateTime(2015, 1, 5, 5)), times)
        Tk = temp.J[findfirst(==(times[k]), temp.time)]
        @test s.J[k] ≈ E.ev_curve(c, 0, false, Tk) * 0.5 / 1000
        own = E.predict(m, temp; times)                     # 2015-01-05 is a Monday
        @test own.J[k] ≈ E.ev_curve(c, 0, true, Tk) * 0.5 / 1000
        # 23:00 UTC is 19:00 on New York's clocks in summer and 18:00 in winter
        @test E.ev_hours([DateTime(2019, 7, 1, 23)]) == ([19], BitVector([true]))
        @test E.ev_hours([DateTime(2019, 1, 7, 23)]) == ([18], BitVector([true]))
        # the clocks skip 2:00 on 10 March 2019 and have 1:00 twice on 3 November
        @test E.ev_hours(DateTime(2019, 3, 10, 5) .+ Hour.(0:3))[1] == [0, 1, 3, 4]
        @test E.ev_hours(DateTime(2019, 11, 3, 4) .+ Hour.(0:3))[1] == [0, 1, 1, 2]
        # with a calendar year, the clocks change on its dates: 10 March 2015 stands for 10 March 2019
        h = E.ev_hours(times; calendar_year=2019)[1]
        @test h[findfirst(==(DateTime(2015, 3, 9, 23)), times)] == 18
        @test h[findfirst(==(DateTime(2015, 3, 10, 23)), times)] == 19
        @test E.ev_hours([DateTime(2050, 7, 1, 23)])[1] == [19]
        # trailing24: the hour and the 23 before it; at the start of the record, the hours there are
        tr = E.predict(E.EVModel(c, Dict("A" => 100_000.0); basis=:trailing24), temp; times, calendar_year=2019)
        for u in (DateTime(2015, 1, 1, 0), DateTime(2015, 3, 2, 17))
            j, r = findfirst(==(u), times), findfirst(==(u), temp.time)
            L = u - Hour(5)
            @test tr.A[j] ≈ E.ev_curve(c, hour(L), dayofweek(E.same_position([u], 2019)[1] - Hour(5)) <= 5,
                                       mean(temp.A[(r - 23):r])) / 1000
        end
        early = E.trailing_mean(temp, [DateTime(2014, 1, 1, 5)]; zones=["A"])
        @test early.A[1] ≈ mean(temp.A[1:6])
        # local_day: every hour of a local standard-time day takes the day's mean temperature
        ld = E.predict(E.EVModel(c, Dict("A" => 100_000.0); basis=:local_day), temp; times, calendar_year=2019)
        day = (temp.time .>= DateTime(2015, 3, 2, 5)) .& (temp.time .< DateTime(2015, 3, 3, 5))
        for u in DateTime(2015, 3, 2, 5) .+ Hour.(0:23)                    # 2 March 2019 is a Saturday
            @test ld.A[findfirst(==(u), times)] ≈ E.ev_curve(c, hour(u - Hour(5)), false, mean(temp.A[day])) / 1000
        end
        lm = E.local_day_mean(temp, times[1:30]; zones=["A"])
        first_day = (temp.time .>= DateTime(2014, 12, 31, 5)) .& (temp.time .< DateTime(2015, 1, 1, 5))
        @test lm.A[1] ≈ mean(temp.A[first_day]) && lm.A[5] == lm.A[1] && lm.A[6] != lm.A[1]
        @test_throws ArgumentError E.predict(m, temp; times=[DateTime(2016, 1, 1)])
    end

    @testset "build writes load_ev_<year>.csv and no EV config" begin
        dir = mktempdir()
        temp = synthetic_temperature(2014:2015)
        m = E.EVModel()
        summary = E.build(temp, [2015], joinpath(dir, "ts"); config_dir=joinpath(dir, "cfg"), ev=m, verbose=false)
        @test summary.component == ["ev"]
        s = CSV.read(joinpath(dir, "ts", "load_ev_2015.csv"), DataFrame)
        @test nrow(s) == 8760 && names(s) == ["datetime"; E.ZONES]
        @test first(s.datetime) == DateTime(2019, 1, 1)
        full = E.predict(m, temp; times=E.standard_hours(2015), calendar_year=2019)
        @test Matrix(s[!, E.ZONES]) ≈ Matrix(full[!, E.ZONES])
        @test !isfile(joinpath(dir, "cfg", "load_ev_config.csv"))
        @test sum(values(E.ev_fleet())) == 3_000_000
        @test sum(values(E.scale_fleet(E.ev_fleet(), 1e6))) ≈ 1e6
        @test E.scale_fleet(E.ev_fleet(), 1e6)["J"] ≈ 589_573 / 3
        # a leap weather year: 29 February is dropped, as for the other components
        temp16 = synthetic_temperature(2016:2016)
        E.build(temp16, [2016], joinpath(dir, "ts"); ev=m, verbose=false)
        @test nrow(CSV.read(joinpath(dir, "ts", "load_ev_2016.csv"), DataFrame)) == 8760
    end

    @testset "command line" begin
        dir = mktempdir()
        prof = write_ev_files(joinpath(dir, "profiles") |> mkpath; kw=(T, s, w, type) -> 1000.0 + s)
        redirect_stdout(devnull) do
            E.run_command(["ev-profiles", "--dir", prof, "--out", joinpath(dir, "p.csv")])
        end
        @test nrow(CSV.read(joinpath(dir, "p.csv"), DataFrame)) == 336
        # files for 1,000 vehicles give a table per 100,000 vehicles
        small = write_ev_files(joinpath(dir, "small") |> mkpath; fleet=1000, kw=(T, s, w, type) -> 10.0)
        redirect_stdout(devnull) do
            E.run_command(["ev-profiles", "--dir", small, "--fleet-size", "1000", "--out", joinpath(dir, "q.csv")])
        end
        @test all(CSV.read(joinpath(dir, "q.csv"), DataFrame).load_kw .≈ 2 * 10.0 * 100)
        temp = synthetic_temperature(2014:2015)
        E.write_table(joinpath(dir, "temp.parquet"), temp)
        args = ["build", "--temperature", joinpath(dir, "temp.parquet"), "--years", "2015", "--ev"]
        redirect_stdout(devnull) do
            E.run_command(vcat(args, ["--series-dir", joinpath(dir, "a")]))
            E.run_command(vcat(args, ["--series-dir", joinpath(dir, "b"), "--ev-fleet", "1500000",
                                      "--ev-basis", "hourly", "--ev-extrapolation", "clamp"]))
            E.run_command(vcat(args, ["--series-dir", joinpath(dir, "c"), "--ev-profiles", joinpath(dir, "p.csv")]))
        end
        a = CSV.read(joinpath(dir, "a", "load_ev_2015.csv"), DataFrame)
        b = CSV.read(joinpath(dir, "b", "load_ev_2015.csv"), DataFrame)
        cc = CSV.read(joinpath(dir, "c", "load_ev_2015.csv"), DataFrame)
        d = E.EVModel(E.ev_curves(), E.scale_fleet(E.ev_fleet(), 1.5e6); basis=:hourly, extrapolation=:clamp)
        full = E.predict(d, temp; times=E.standard_hours(2015), calendar_year=2019)
        @test Matrix(b[!, E.ZONES]) ≈ Matrix(full[!, E.ZONES])
        dflt = E.predict(E.EVModel(), temp; times=E.standard_hours(2015), calendar_year=2019)
        @test Matrix(a[!, E.ZONES]) ≈ Matrix(dflt[!, E.ZONES])
        # the synthetic profile's hour h averages steps 4h to 4h + 3: 2 types x (1000 + 4h + 1.5) kW per 100,000
        @test cc.A[6] ≈ 2 * (1000 + 4 * 0 + 1.5) * 370_421 / 1e5 / 1000      # 05:00 UTC, hour 0 local
        @test_throws ArgumentError redirect_stdout(devnull) do
            E.run_command(["build", "--temperature", joinpath(dir, "temp.parquet"), "--years", "2015",
                           "--series-dir", joinpath(dir, "d"), "--ev-fleet", "10"]; testing=true)
        end
    end
end
