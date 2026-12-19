using Artifacts

# Artifacts.toml only: these tests download nothing.
@testset "published artifacts" begin
    entries = Artifacts.load_artifacts_toml(M.ARTIFACTS_TOML)
    experiments = ["historical"; ["rcp$(r)$(v)_$(p)" for r in ("45", "85") for v in ("cooler", "hotter")
                                  for p in ("2020_2059", "2060_2099")]]
    expected = ["ny_networks", "neighbor_networks", "ny_load_historical", ("neighbor_load_" .* experiments)...]
    @test M.published_names() == sort(expected)
    releases = String[]
    for name in expected
        e = entries[name]
        @test e["lazy"] == true
        @test occursin(r"^[0-9a-f]{40}$", e["git-tree-sha1"])
        d = only(e["download"])
        @test occursin(r"^[0-9a-f]{64}$", d["sha256"])
        @test startswith(d["url"], "https://github.com/acorn-model/NYLoadModel.jl/releases/download/")
        @test endswith(d["url"], "/$name.tar.gz")
        push!(releases, dirname(d["url"]))
    end
    @test allequal(releases)  # one release holds every artifact
    @test_throws ArgumentError M.published_path("no_such_artifact")
end
