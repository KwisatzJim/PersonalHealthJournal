import SwiftData
import SwiftUI

enum SymptomCatalogSeeder {
    private static let defaultFavoriteNames = [
        "Headache",
        "Fatigue",
        "Concentration Difficulty",
        "Memory Difficulty",
        "Light Sensitivity",
        "Sound Sensitivity",
        "Dizziness / Vertigo",
        "Tremor / Shaking"
    ]

    private static let builtInSymptoms: [(name: String, category: String)] = [
        ("Concentration Difficulty", "Cognitive"),
        ("Memory Difficulty", "Cognitive"),
        ("Word-Finding Difficulty", "Cognitive"),
        ("Mental Fatigue / Brain Fog", "Cognitive"),
        ("Confusion or Disorientation", "Cognitive"),
        ("Difficulty Multitasking", "Cognitive"),
        ("Slowed Thinking", "Cognitive"),
        ("Headache", "Neurological / Sensory"),
        ("Dizziness / Vertigo", "Neurological / Sensory"),
        ("Balance or Coordination Problems", "Neurological / Sensory"),
        ("Tremor / Shaking", "Neurological / Sensory"),
        ("Light Sensitivity", "Neurological / Sensory"),
        ("Sound Sensitivity", "Neurological / Sensory"),
        ("Visual Disturbance", "Neurological / Sensory"),
        ("Ringing in Ears", "Neurological / Sensory"),
        ("Numbness / Tingling", "Neurological / Sensory"),
        ("Fatigue", "General Physical"),
        ("Pain / Body Aches", "General Physical"),
        ("Weakness", "General Physical"),
        ("Nausea", "General Physical"),
        ("Appetite Change", "General Physical"),
        ("Digestive Symptoms", "General Physical"),
        ("Shortness of Breath", "General Physical"),
        ("Palpitations", "General Physical")
    ]

    static func seedIfNeeded(in modelContext: ModelContext) throws {
        let existingSymptoms = try modelContext.fetch(FetchDescriptor<SymptomDefinition>())
        let existingBuiltInNames = Set(
            existingSymptoms
                .filter(\.isBuiltIn)
                .map { $0.name.lowercased() }
        )

        for (catalogIndex, symptom) in builtInSymptoms.enumerated()
        where !existingBuiltInNames.contains(symptom.name.lowercased()) {
            let favoriteIndex = defaultFavoriteNames.firstIndex(of: symptom.name)
            let definition = SymptomDefinition(
                name: symptom.name,
                category: symptom.category,
                isBuiltIn: true,
                isFavorite: favoriteIndex != nil,
                sortOrder: favoriteIndex ?? (100 + catalogIndex),
                healthKitMappingIdentifier: HealthKitSymptomMapping.mapping(
                    forLocalName: symptom.name,
                    isBuiltIn: true
                )?.identifier.rawValue
            )
            modelContext.insert(definition)
        }

        for symptom in existingSymptoms where symptom.isBuiltIn {
            let identifier = HealthKitSymptomMapping.mapping(
                forLocalName: symptom.name,
                isBuiltIn: true
            )?.identifier.rawValue
            if symptom.healthKitMappingIdentifier != identifier {
                symptom.healthKitMappingIdentifier = identifier
            }
        }

        if modelContext.hasChanges {
            try modelContext.save()
        }
    }
}

struct SymptomCatalogView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \SymptomDefinition.sortOrder) private var symptoms: [SymptomDefinition]

    @State private var showingNewSymptom = false
    @State private var editingSymptom: SymptomDefinition?
    @State private var errorMessage: String?

    private let categories = [
        "Cognitive",
        "Neurological / Sensory",
        "General Physical",
        "Custom"
    ]

    var body: some View {
        List {
            Section {
                if favoriteSymptoms.isEmpty {
                    Text("No favorite symptoms.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(favoriteSymptoms) { symptom in
                        symptomRow(symptom)
                    }
                    .onMove(perform: moveFavorites)
                }
            } header: {
                Text("Favorites")
            } footer: {
                Text("Tap Edit to reorder favorites. Tap a star to remove a favorite.")
            }

            ForEach(categories, id: \.self) { category in
                let categorySymptoms = activeNonfavorites.filter { $0.category == category }

                if !categorySymptoms.isEmpty {
                    Section(category) {
                        ForEach(categorySymptoms) { symptom in
                            symptomRow(symptom)
                        }
                    }
                }
            }

            if !archivedCustomSymptoms.isEmpty {
                Section("Archived Custom Symptoms") {
                    ForEach(archivedCustomSymptoms) { symptom in
                        HStack {
                            Text(symptom.name)

                            Spacer()

                            Button("Restore") {
                                restore(symptom)
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
            }
        }
        .navigationTitle("Symptoms")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                EditButton()
            }

            ToolbarItem(placement: .primaryAction) {
                Button("Add Symptom", systemImage: "plus") {
                    showingNewSymptom = true
                }
            }
        }
        .sheet(isPresented: $showingNewSymptom) {
            SymptomEditorView()
        }
        .sheet(item: $editingSymptom) { symptom in
            SymptomEditorView(symptom: symptom)
        }
        .alert("Unable to Save", isPresented: showError) {
            Button("OK") {
                errorMessage = nil
            }
        } message: {
            Text(errorMessage ?? "The symptom catalog could not be updated.")
        }
    }

    private var favoriteSymptoms: [SymptomDefinition] {
        symptoms.filter { $0.isActive && $0.isFavorite }
    }

    private var activeNonfavorites: [SymptomDefinition] {
        symptoms.filter { $0.isActive && !$0.isFavorite }
    }

    private var archivedCustomSymptoms: [SymptomDefinition] {
        symptoms.filter { !$0.isBuiltIn && !$0.isActive }
    }

    @ViewBuilder
    private func symptomRow(_ symptom: SymptomDefinition) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(symptom.name)

                if symptom.isBuiltIn {
                    Text(symptom.category)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            if !symptom.isBuiltIn {
                Button("Rename", systemImage: "pencil") {
                    editingSymptom = symptom
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityLabel("Rename \(symptom.name)")
            }

            Button {
                toggleFavorite(symptom)
            } label: {
                Image(systemName: symptom.isFavorite ? "star.fill" : "star")
                    .foregroundStyle(symptom.isFavorite ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.borderless)
            .frame(minWidth: 44, minHeight: 44)
            .accessibilityLabel(
                symptom.isFavorite
                    ? "Remove \(symptom.name) from Favorites"
                    : "Add \(symptom.name) to Favorites"
            )
        }
        .swipeActions {
            if !symptom.isBuiltIn {
                Button("Archive", systemImage: "archivebox") {
                    archive(symptom)
                }
                .tint(.orange)
            }
        }
    }

    private var showError: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    private func toggleFavorite(_ symptom: SymptomDefinition) {
        symptom.isFavorite.toggle()

        if symptom.isFavorite {
            symptom.sortOrder = (favoriteSymptoms.map(\.sortOrder).max() ?? -1) + 1
        }

        saveChanges()
    }

    private func moveFavorites(from source: IndexSet, to destination: Int) {
        var reordered = favoriteSymptoms
        reordered.move(fromOffsets: source, toOffset: destination)

        for (index, symptom) in reordered.enumerated() {
            symptom.sortOrder = index
        }

        saveChanges()
    }

    private func archive(_ symptom: SymptomDefinition) {
        symptom.isActive = false
        symptom.isFavorite = false
        saveChanges()
    }

    private func restore(_ symptom: SymptomDefinition) {
        symptom.isActive = true
        saveChanges()
    }

    private func saveChanges() {
        do {
            try modelContext.save()
        } catch {
            modelContext.rollback()
            errorMessage = "The symptom catalog could not be updated. Please try again."
        }
    }
}

private struct SymptomEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query private var symptoms: [SymptomDefinition]

    let symptom: SymptomDefinition?

    @State private var name: String
    @State private var errorMessage: String?

    init(symptom: SymptomDefinition? = nil) {
        self.symptom = symptom
        _name = State(initialValue: symptom?.name ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Custom Symptom") {
                    TextField("Symptom name", text: $name)
                        .textInputAutocapitalization(.sentences)
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(symptom == nil ? "New Symptom" : "Rename Symptom")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        save()
                    }
                }
            }
        }
    }

    private func save() {
        let normalizedName = name.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !normalizedName.isEmpty else {
            errorMessage = "Enter a symptom name."
            return
        }

        let isDuplicate = symptoms.contains {
            $0.id != symptom?.id
                && $0.name.localizedCaseInsensitiveCompare(normalizedName) == .orderedSame
        }

        guard !isDuplicate else {
            errorMessage = "A symptom with this name already exists."
            return
        }

        if let symptom {
            symptom.name = normalizedName
        } else {
            let nextSortOrder = (symptoms.map(\.sortOrder).max() ?? -1) + 1
            modelContext.insert(
                SymptomDefinition(
                    name: normalizedName,
                    category: "Custom",
                    isBuiltIn: false,
                    sortOrder: nextSortOrder
                )
            )
        }

        do {
            try modelContext.save()
            dismiss()
        } catch {
            modelContext.rollback()
            errorMessage = "The symptom could not be saved. Please try again."
        }
    }
}
