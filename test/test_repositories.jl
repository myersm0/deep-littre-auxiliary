@testset "repositories" begin
	@testset "patches come from deep-littre" begin
		@test isfile(default_patches)
		@test checked_patches(default_patches) == default_patches
		@test isnothing(checked_patches("none"))
		@test_throws "no patch file" checked_patches("no/such/patches.toml")
	end

	is_hash(text) = occursin(r"^[0-9a-f]{40}$", text)

	@testset "a run names the code of both repositories" begin
		state = repository_state()
		is_named(::Checkout) = is_hash(state["deep_littre_commit"])
		is_named(::InstalledBranch) = is_hash(state["deep_littre_tree"])
		@test is_named(deep_littre_source())
		@test is_hash(state["auxiliary_commit"])
	end

	@testset "deep-littre is a checkout or an installed branch" begin
		function source(entry)
			manifest_path = joinpath(mktempdir(), "Manifest.toml")
			write(manifest_path, "[[deps.DeepLittre]]\n", entry)
			return deep_littre_source(manifest_path)
		end
		tree = "8335f23004e187642f9753f5c4bdf70595549992"
		@test source("path = \"somewhere\"\n") == Checkout(deep_littre_root)
		installed = source("git-tree-sha1 = \"$(tree)\"\nrepo-rev = \"main\"\n")
		@test installed == InstalledBranch("main", tree)
		@test code_label(installed) == "tree-8335f23"
		@test !source_state(installed)["deep_littre_dirty"]
	end

	@testset "a directory outside git counts as dirty" begin
		directory = mktempdir()
		@test commit(directory) == "unknown"
		@test is_dirty(directory)
	end
end
