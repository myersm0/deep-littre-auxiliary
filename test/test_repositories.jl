@testset "repositories" begin
	@testset "patches come from deep-littre" begin
		@test isfile(default_patches)
		@test checked_patches(default_patches) == default_patches
		@test isnothing(checked_patches("none"))
		@test_throws "no patch file" checked_patches("no/such/patches.toml")
	end

	@testset "a run names the commit of both repositories" begin
		state = repository_state()
		@test occursin(r"^[0-9a-f]{40}$", state["deep_littre_commit"])
		@test state["auxiliary_commit"] != state["deep_littre_commit"]
	end

	@testset "a directory outside git counts as dirty" begin
		directory = mktempdir()
		@test commit(directory) == "unknown"
		@test is_dirty(directory)
	end
end
