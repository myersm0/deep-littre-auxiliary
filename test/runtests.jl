using Test
using DeepLittre
using JSON
using TOML
using Unicode
using DeepLittre: Source, Census, Adjudication
using DeepLittre.Adjudication: ProjectedSpan

const tools = joinpath(@__DIR__, "..", "tools", "benchmark")

include(joinpath(tools, "repositories.jl"))
include(joinpath(tools, "answers.jl"))
include(joinpath(tools, "annotation.jl"))
include(joinpath(tools, "scoring.jl"))
include(joinpath(tools, "rules.jl"))
include(joinpath(tools, "runs.jl"))
include(joinpath(tools, "headwords.jl"))

module ReplayTool
	include(joinpath(@__DIR__, "..", "tools", "benchmark", "replay.jl"))
end

const test_corpus = joinpath(deep_littre_root, "test", "corpus", "source")

@testset "deep-littre-auxiliary" begin
	include("test_repositories.jl")
	include("test_headwords.jl")
	include("test_answers.jl")
	include("test_commit.jl")
	include("test_replay.jl")
	include("test_rules.jl")
	include("test_development_gold.jl")
end
