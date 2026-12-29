text_at(target, span::ProjectedSpan) = String(slice(target, span))

@testset "reading an answer" begin
	reason(content) =
		try
			parse_answer(content)
			nothing
		catch failure
			failure isa UnusableAnswer || rethrow()
			failure.reason
		end

	answer = parse_answer(
		"""{"outcome": "positive", "nodes": [{"forms": ["a", "b"], "gloss": " c "}]}""",
	)
	@test answer.outcome isa Positive
	@test only(answer.nodes).forms == ["a", "b"]
	@test only(answer.nodes).gloss == "c"

	@test isempty(parse_answer("""{"outcome": "negative"}""").nodes)
	@test only(
		parse_answer("""{"outcome": "positive", "nodes": [{"forms": ["a"]}]}""").nodes,
	).gloss == ""

	@test reason("positive") == "not JSON"
	@test reason("[]") == "not a JSON object"
	@test reason("""{"outcome": "maybe"}""") == "no recognized outcome"
	@test reason("""{"outcome": "positive", "nodes": {}}""") == "nodes is not a list"
	@test reason("""{"outcome": "positive", "nodes": ["a"]}""") ==
		"a node is not a JSON object"
	@test reason("""{"outcome": "positive", "nodes": [{"forms": "a"}]}""") ==
		"a node's forms are not a list of strings"
	@test reason("""{"outcome": "positive", "nodes": [{"forms": ["a"], "gloss": 1}]}""") ==
		"a node's gloss is not a string"
end

@testset "locating text" begin
	target = "Fig. Être sur l’eau, être  porté ; être sur l’eau, flotter."
	found(fragment; cursor = 1) = text_at(target, locate(target, fragment, "form", cursor))

	@testset "case, spacing and apostrophes are forgiven" begin
		@test found("être sur l'eau") == "Être sur l’eau"
		@test found("ÊTRE PORTÉ") == "être  porté"
	end

	@testset "a match grows to whole words and drops a trailing separator" begin
		@test found("flott") == "flotter."
		@test found("Être sur l’eau,") == "Être sur l’eau"
	end

	@testset "the first occurrence after the cursor wins, or else the first of all" begin
		repeated = "un bien, deux biens, un bien."
		span_after(cursor) = locate(repeated, "un bien", "form", cursor).start_byte
		@test span_after(1) == 1
		@test span_after(5) == findlast("un bien", repeated).start
		@test span_after(ncodeunits(repeated)) == 1
	end

	@testset "text that is not there is refused" begin
		@test_throws UnlocatedText found("couler")
	end

	@testset "a blank form is refused" begin
		@test_broken isempty(occurrences(target, ""))
	end
end

@testset "locating nodes" begin
	target = "Rendre le dernier soupir, les derniers soupirs, mourir."
	node = only(
		located_nodes(
			target,
			[ProposedNode(["les derniers soupirs", "Rendre le dernier soupir"], "mourir.")],
		),
	)
	@test text_at(target, node.span) == target
	@test [text_at(target, form) for form in node.forms] ==
		["Rendre le dernier soupir", "les derniers soupirs"]
	@test text_at(target, node.gloss) == "mourir."

	@test isempty(located_nodes(target, [ProposedNode(String[], "")]))
end
