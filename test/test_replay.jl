@testset "replaying a run" begin
	documents = Source.read_corpus(test_corpus)
	corpus = Census.census(documents)
	harness = Adjudication.Harness(documents, corpus, Adjudication.Store(mktempdir()))
	pass = Adjudication.pass_definition("decomposition")
	procedure = "ollama/test/decomposition-00"

	openings = [
		"Femme de bien, femme",
		"Demander la liberté, demander",
		"Sur la vie, au risque",
		"INSOLVABILITÉ. Ajoutez",
	]
	items = map(openings) do opening
		return only(
			item for block in Adjudication.eligible(pass, corpus)
			for item in (Adjudication.adjudication_item(harness, block, ""),)
			if startswith(item.projection.text, opening)
		)
	end
	femme, demander, _, heading_only = items

	positive(form, gloss) = JSON.json(
		Dict("outcome" => "positive", "nodes" => [Dict("forms" => [form], "gloss" => gloss)]),
	)
	item_id(number) = "sample:$(lpad(number, 4, '0'))"
	sample_item(number) = SampleItem(
		item_id(number), number, Adjudication.anchor_key(items[number].block.raw_span),
		Adjudication.surface_sha256(items[number]),
	)
	saved(number, status, content; extra...) = merge(
		Dict{String, Any}(
			"item_id" => item_id(number),
			"rank" => number,
			"surface_sha256" => sample_item(number).surface_sha256,
			"status" => status,
			"content" => content,
			"thinking" => "at length",
		),
		Dict{String, Any}(String(key) => value for (key, value) in extra),
	)
	committed(item, content) =
		committed_answer(harness, pass, item, content; decision_procedure = procedure).record

	function write_lines(path, lines)
		open(path, "w") do io
			foreach(line -> println(io, line), lines)
		end
		return nothing
	end

	function write_sample(directory)
		write_lines(joinpath(directory, "membership.tsv"), [
			"rank\titem_id\tfile\tstart_byte\tend_byte\tsurface_sha256";
			[
				join((number, member.item_id, member.anchor..., member.surface_sha256), '\t')
				for (number, member) in ((n, sample_item(n)) for n in eachindex(items))
			]
		])
		return directory
	end

	function write_run(directory, responses, records)
		open(joinpath(directory, "run.toml"), "w") do io
			TOML.print(io, Dict(
				"sample_id" => "sample",
				"decision_procedure" => procedure,
				"repository_commit" => "0123456",
			))
		end
		write_lines(joinpath(directory, "responses.jsonl"), JSON.json.(responses))
		write_lines(joinpath(directory, "records.jsonl"), record_line.(records))
		return directory
	end

	femme_answer = positive(
		"Femme de bien", "femme dont la fidélité conjugale est irréprochable.",
	)
	demander_answer = positive("Demander la liberté", "demander la permission.")
	missing_text = positive("Demander la lune", "")

	responses = [
		saved(1, "committed", femme_answer; attempt = 1),
		saved(2, "unlocated_text", missing_text; attempt = 1),
		saved(2, "transport_error", nothing),
		saved(2, "committed", demander_answer; attempt = 2),
		saved(3, "unusable_answer", "not json"; attempt = 1),
		saved(3, "unusable_answer", "not json"; attempt = 2),
		saved(4, "committed", nothing; rule = "heading_only_supplement"),
	]
	records = [
		committed(femme, femme_answer),
		committed(demander, demander_answer),
		committed_rule(harness, pass, heading_only, HeadingOnlySupplement()),
	]

	sample_dir = write_sample(mktempdir())
	no_blocks = Set{Tuple{String, String}}()

	function replayed(responses, records; protected = no_blocks, against = nothing)
		run_dir = write_run(mktempdir(), responses, records)
		output_dir = joinpath(mktempdir(), "replay")
		changes = redirect_stdout(devnull) do
			ReplayTool.replay(
				harness, pass, sample_dir, run_dir, output_dir;
				protected, against = something(against, run_dir),
			)
		end
		return changes, output_dir
	end

	read_output(output_dir, name) = read(joinpath(output_dir, name), String)

	@testset "unchanged code reproduces the run" begin
		changes, output_dir = replayed(responses, records)
		@test changes == Dict("same record" => 3, "same failure" => 1)
		@test isempty(read_output(output_dir, "changes.txt"))
		@test occursin("0 of 4 blocks differ", read_output(output_dir, "summary.txt"))
	end

	@testset "the replay is a run directory of its own" begin
		_, output_dir = replayed(responses, records)
		header = TOML.parsefile(joinpath(output_dir, "run.toml"))
		@test header["sample_id"] == "sample"
		@test header["original_run"]["repository_commit"] == "0123456"
		@test all(header[key] == value for (key, value) in repository_state())
		@test !haskey(header, "repository_commit")

		lines = JSON.parse.(readlines(joinpath(output_dir, "responses.jsonl")))
		@test length(lines) == 6
		@test !any(line -> haskey(line, "thinking"), lines)
		@test lines[3]["attempt"] == 2
	end

	@testset "an earlier attempt that commits now is kept" begin
		were_rejected = [
			saved(2, "structural_conflict", demander_answer; attempt = 1),
			saved(2, "committed", positive("Demander", ""); attempt = 2),
		]
		changes, output_dir = replayed(
			were_rejected, [committed(demander, positive("Demander", ""))],
		)
		@test changes == Dict("an earlier attempt commits now" => 1)
		listing = read_output(output_dir, "changes.txt")
		@test occursin("[form Demander]", listing)
		@test occursin("[form Demander la liberté]", listing)
	end

	@testset "a record the code would no longer write is reported" begin
		changes, _ = replayed(responses[1:1], [committed(femme, positive("Femme", ""))])
		@test changes == Dict("same attempt, different record" => 1)

		changes, _ = replayed([saved(1, "unlocated_text", femme_answer)], [])
		@test changes == Dict("failed before, commits now" => 1)

		changes, _ = replayed(
			[saved(2, "committed", missing_text)], [committed(demander, demander_answer)],
		)
		@test changes == Dict("committed before, fails now" => 1)
	end

	@testset "a rule that no longer decides its block is reported" begin
		changes, _ = replayed(
			[saved(1, "committed", nothing; rule = "labels_only")],
			[committed_rule(harness, pass, femme, LabelsOnly())],
		)
		@test changes == Dict("committed before, fails now" => 1)
	end

	@testset "a protected block is counted but not listed" begin
		member = sample_item(1)
		changes, output_dir = replayed(
			[saved(1, "unlocated_text", femme_answer)], [];
			protected = Set([(first(member.anchor), member.surface_sha256)]),
		)
		@test changes == Dict("failed before, commits now" => 1)
		@test isempty(read_output(output_dir, "changes.txt"))
		@test occursin("not listed", read_output(output_dir, "summary.txt"))
	end

	@testset "a replay can be compared with an earlier replay" begin
		were_rejected = [saved(1, "unlocated_text", femme_answer)]
		_, earlier = replayed(were_rejected, [])
		changes, _ = replayed(were_rejected, []; against = earlier)
		@test changes == Dict("same record" => 1)
		@test_throws "does not cover" replayed(responses, records; against = earlier)
	end

	@testset "what to look out for is counted and listed" begin
		gloss_first = positive("femme dont la fidélité", "Femme de bien")
		_, output_dir = replayed([saved(1, "unlocated_text", gloss_first)], [])
		@test occursin(
			r"a gloss before its form +1\b", read_output(output_dir, "summary.txt"),
		)
		@test occursin("[gloss Femme de bien]", read_output(output_dir, "traits.txt"))

		_, output_dir = replayed(
			[saved(1, "unlocated_text", gloss_first)], [];
			protected = Set([(first(sample_item(1).anchor), sample_item(1).surface_sha256)]),
		)
		@test isempty(read_output(output_dir, "traits.txt"))
	end

	@testset "protected samples have to be found" begin
		samples_dir = mktempdir()
		add_sample(name, role) = write(
			joinpath(mkpath(joinpath(samples_dir, name)), "manifest.toml"),
			"role = \"$(role)\"\n",
		)
		@test_throws "no samples at" ReplayTool.protected_sample_dirs(
			joinpath(samples_dir, "missing"),
		)
		add_sample("first", "development")
		@test_throws "no protected or final sample" ReplayTool.protected_sample_dirs(
			samples_dir,
		)
		add_sample("second", "protected")
		@test basename.(ReplayTool.protected_sample_dirs(samples_dir)) == ["second"]
	end

	@testset "an existing directory is left alone" begin
		run_dir = write_run(mktempdir(), responses[1:1], records[1:1])
		@test_throws "already exists" ReplayTool.replay(
			harness, pass, sample_dir, run_dir, mktempdir(); protected = no_blocks,
		)
	end
end
