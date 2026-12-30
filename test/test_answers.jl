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
		@test_throws UnlocatedText found("")
		@test_throws UnlocatedText found("  ")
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
	@test text_at(target, only(node.glosses)) == "mourir."

	@test isempty(located_nodes(target, [ProposedNode(String[], "")]))
end

@testset "a form is taken from the copy nearest before its gloss" begin
	located(target, nodes...) = located_nodes(target, collect(ProposedNode, nodes))
	starts(node) = [form.start_byte for form in node.forms]
	byte_of(target, pattern) = first(findlast(pattern, target))

	@testset "a copy in the heading is passed over" begin
		target = "Avoir affaire. On dit avoir affaire, être occupé."
		node = only(located(target, ProposedNode(["avoir affaire"], "être occupé.")))
		@test starts(node) == [byte_of(target, "avoir affaire")]
		repeated = "Aider à. Remarque. Aider à, prêter secours."
		node = only(located(repeated, ProposedNode(["Aider à"], "prêter secours.")))
		@test starts(node) == [byte_of(repeated, "Aider à")]
	end

	@testset "several forms are taken working back from the gloss" begin
		target = "Bien, mal. Un bien, un mal, choses contraires."
		node = only(located(target, ProposedNode(["Un bien", "un mal"], "choses contraires.")))
		@test starts(node) == [byte_of(target, "Un bien"), byte_of(target, "un mal")]

		twice = "La mouche, mouche à miel ; la mouche, mouche à miel, abeille."
		node = only(
			located(twice, ProposedNode(["la mouche", "mouche à miel"], "abeille.")),
		)
		@test starts(node) ==
			[byte_of(twice, "la mouche"), byte_of(twice, "mouche à miel")]
	end

	@testset "part of a longer word is not a copy" begin
		target = "Air, terme de l'éclairage, vent."
		node = only(located(target, ProposedNode(["Air"], "vent.")))
		@test starts(node) == [1]
		lowercase_target = "Un air, dans un éclair, vent."
		node = only(located(lowercase_target, ProposedNode(["air"], "vent.")))
		@test text_at(lowercase_target, only(node.forms)) == "air"
	end

	@testset "a form with no copy before its gloss stays where it was" begin
		target = "Petits bâtiments nommés vaisseaux plats."
		node = only(
			located(target, ProposedNode(["vaisseaux plats."], "Petits bâtiments")),
		)
		@test text_at(target, only(node.forms)) == "vaisseaux plats."
	end

	@testset "a form without a gloss takes the first copy, as before" begin
		node = only(located("Un bien, un autre, un bien.", ProposedNode(["Un bien"], "")))
		@test starts(node) == [1]
	end
end

@testset "nodes that repeat a form are joined" begin
	located(target, nodes...) = located_nodes(target, collect(ProposedNode, nodes))
	glosses(target, node) = [text_at(target, gloss) for gloss in node.glosses]

	@testset "each gloss is looked for after the one before" begin
		target = "Mettre à bas, jeter bas. Fig. jeter bas."
		node = only(
			located(
				target,
				ProposedNode(["Mettre à bas"], "jeter bas."),
				ProposedNode(["Mettre à bas"], "jeter bas."),
			),
		)
		@test [gloss.start_byte for gloss in node.glosses] ==
			first.(findall("jeter bas.", target))
	end

	@testset "a form printed twice stays two nodes" begin
		target = "Mettre à bas, démolir. Mettre à bas, enfanter."
		nodes = located(
			target,
			ProposedNode(["Mettre à bas"], "démolir."),
			ProposedNode(["Mettre à bas"], "enfanter."),
		)
		@test glosses(target, nodes[1]) == ["démolir."]
		@test glosses(target, nodes[2]) == ["enfanter."]
	end

	@testset "a later copy does not draw a gloss away from the form before it" begin
		target = "Mettre à bas, démolir. Fig. ruiner. Mettre à bas, enfanter."
		nodes = located(
			target,
			ProposedNode(["Mettre à bas"], "démolir."),
			ProposedNode(["Mettre à bas"], "ruiner."),
			ProposedNode(["Mettre à bas"], "enfanter."),
		)
		@test [glosses(target, node) for node in nodes] ==
			[["démolir.", "ruiner."], ["enfanter."]]
	end

	@testset "the same node given twice is not joined to itself" begin
		target = "Mettre à bas, démolir."
		same = ProposedNode(["Mettre à bas"], "démolir.")
		@test length(located(target, same, same)) == 2
	end
end
