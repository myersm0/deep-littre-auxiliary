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

	@testset "one form given twice, with two glosses, is one node" begin
		item = item_opening("Traîner dans la boue")
		record = committed(item, [
			ProposedNode(["Traîner dans la boue"], "traîner dans les rues boueuses."),
			ProposedNode(["Traîner dans la boue"], "diffamer."),
		])
		@test annotated(item.projection.text, record) ==
			"⟦[form Traîner dans la boue], [gloss traîner dans les rues boueuses.] " *
			"Fig. [gloss diffamer.]⟧"
	end

	@testset "the same node given twice is rejected" begin
		same = ProposedNode(["Traîner dans la boue"], "traîner dans les rues boueuses.")
		@test category(item_opening("Traîner dans la boue"), [same, same]) ==
			"structural_conflict"
	end

	@testset "a form inside another form's gloss is accepted and drawn inside it" begin
		item = item_opening("Payer les boues et lanternes")
		outer = ProposedNode(
			["Payer les boues et lanternes"],
			"se disait autrefois de la taxe à payer pour boues et lanternes.",
		)
		drawn(inner) = annotated(
			item.projection.text, committed(item, [outer, ProposedNode([inner], "")]),
		)
		@test drawn("taxe à payer") ==
			"⟦[form Payer les boues et lanternes], [gloss se disait autrefois de la " *
			"⟦[form taxe à payer]⟧ pour boues et lanternes.]⟧"
		@test drawn("se disait") ==
			"⟦[form Payer les boues et lanternes], [gloss ⟦[form se disait]⟧ " *
			"autrefois de la taxe à payer pour boues et lanternes.]⟧"
		@test drawn("pour boues et lanternes.") ==
			"⟦[form Payer les boues et lanternes], [gloss se disait autrefois de la " *
			"taxe à payer ⟦[form pour boues et lanternes.]⟧]⟧"
	end

	@testset "a gloss repeated as a form is rejected" begin
		gloss = "se disait autrefois de la taxe à payer pour boues et lanternes."
		@test category(item_opening("Payer les boues et lanternes"), [
			ProposedNode(["Payer les boues et lanternes"], gloss),
			ProposedNode([gloss], ""),
		]) == "structural_conflict"
	end
end
