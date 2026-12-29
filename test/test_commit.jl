@testset "committing an answer" begin
	documents = Source.read_corpus(test_corpus)
	corpus = Census.census(documents)
	harness = Adjudication.Harness(documents, corpus, Adjudication.Store(mktempdir()))
	pass = Adjudication.pass_definition("decomposition")
	items = [
		Adjudication.adjudication_item(harness, block, "")
		for block in Adjudication.eligible(pass, corpus)
	]
	item_opening(text) = only(
		filter(item -> startswith(item.projection.text, text), items),
	)

	function committed(item, nodes::Vector{ProposedNode})
		answer = ProposedAnswer(Positive(), nodes)
		return Adjudication.commit!(
			harness, pass, item, decision(answer.outcome, answer, item.projection.text);
			decision_procedure = "test",
		)
	end

	category(item, nodes) =
		try
			committed(item, nodes)
			"committed"
		catch failure
			failure isa Adjudication.ReviewItem || rethrow()
			failure.category
		end

	@testset "what no node covers becomes a residual" begin
		item = item_opening("Familièrement. Avaler des poires d'angoisse")
		record = committed(item, [
			ProposedNode(
				["Avaler des poires d'angoisse"],
				"subir des mortifications, de vifs déplaisirs.",
			),
		])
		@test annotated(item.projection.text, record) ==
			"«Familièrement.» ⟦[form Avaler des poires d'angoisse], " *
			"[gloss subir des mortifications, de vifs déplaisirs.]⟧"
	end

	@testset "negative and unresolved answers carry no nodes" begin
		item = item_opening("Homme de bien, gens de bien")
		for outcome in (Negative(), Unresolved())
			answer = ProposedAnswer(outcome, ProposedNode[])
			record = Adjudication.commit!(
				harness, pass, item, decision(outcome, answer, item.projection.text);
				decision_procedure = "test",
			)
			@test isempty(record.assertions)
		end
	end

	# both rejections are expected to change with the new geometry
	@testset "one form with two glosses is rejected" begin
		@test category(item_opening("Traîner dans la boue"), [
			ProposedNode(["Traîner dans la boue"], "traîner dans les rues boueuses."),
			ProposedNode(["Traîner dans la boue"], "diffamer."),
		]) == "structural_conflict"
	end

	@testset "a form inside another form's gloss is rejected" begin
		@test category(item_opening("Payer les boues et lanternes"), [
			ProposedNode(
				["Payer les boues et lanternes"],
				"se disait autrefois de la taxe à payer pour boues et lanternes.",
			),
			ProposedNode(["taxe à payer"], ""),
		]) == "structural_conflict"
	end
end
