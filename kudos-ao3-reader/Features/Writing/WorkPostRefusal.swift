import SwiftUI

struct WorkPostRefusal {
    enum Field: String, CaseIterable {
        case title = "Title"
        case rating = "Rating"
        case warnings = "Archive Warning"
        case fandoms = "Fandoms"
        case language = "Language"
        case text = "Work Text"

        enum Destination: Equatable {
            case row(Field)
            case tagEditor(Field)
        }

        var destination: Destination {
            switch self {
            case .warnings, .fandoms: .tagEditor(self)
            case .title, .rating, .language, .text: .row(self)
            }
        }

        var actionTitle: String {
            switch self {
            case .title: "Edit Title"
            case .rating: "Choose Rating"
            case .warnings: "Choose Warning"
            case .fandoms: "Add Fandom"
            case .language: "Choose Language"
            case .text: "Edit Work Text"
            }
        }

        fileprivate var namePattern: String {
            switch self {
            case .title: #"\btitle\b"#
            case .rating: #"\brating\b"#
            case .warnings: #"\b(?:archive )?warnings?\b"#
            case .fandoms: #"\bfandoms?\b"#
            case .language: #"\blanguage\b"#
            case .text: #"\b(?:work text|chapter (?:1 )?text|chapter content)\b"#
            }
        }

        fileprivate var requirement: String {
            switch self {
            case .title: "a title"
            case .rating: "a rating"
            case .warnings: "an archive warning"
            case .fandoms: "a fandom"
            case .language: "a language"
            case .text: "work text"
            }
        }
    }

    let field: Field?
    let message: String

    init(error: Error, form: AO3WorkForm, isTextSavedOnDevice: Bool, deviceName: String) {
        let writeError = error as? AO3WorkWriteError
        let reason = UserFacingError.message(for: error)
        let missing = form.missingRequiredFields().compactMap(Field.init(rawValue:))
        let requiredByAO3: Bool
        switch writeError {
        case .missingRequiredFields(let names):
            field = names.compactMap(Field.init(rawValue:)).first ?? missing.first
            requiredByAO3 = true
        case .rejected(let details):
            field = Field.allCases.compactMap { candidate in
                details.range(of: candidate.namePattern, options: [.regularExpression, .caseInsensitive])
                    .map { (field: candidate, position: $0.lowerBound) }
            }.min { $0.position < $1.position }?.field ?? missing.first
            requiredByAO3 = details.range(
                of: #"\b(?:required|blank|empty|missing|at least one)\b"#,
                options: [.regularExpression, .caseInsensitive]
            ) != nil
        default:
            field = missing.first
            requiredByAO3 = false
        }

        let explanation: String
        if let field, requiredByAO3 || missing.contains(field) {
            explanation = "AO3 requires \(field.requirement)."
        } else if let field {
            explanation = "Check \(field.requirement) on the form and try again."
        } else {
            explanation = reason
        }
        let reassurance = WorkEditView.postRefusalMessage(
            explanation, isTextSavedOnDevice: isTextSavedOnDevice, deviceName: deviceName
        )
        let details = error.localizedDescription
        message = details == explanation ? reassurance : "\(reassurance)\n\n\(details)"
    }
}

extension View {
    func workPostRefusalAlert(
        _ refusal: Binding<WorkPostRefusal?>,
        edit: @escaping () -> Void,
        fix: @escaping (WorkPostRefusal.Field.Destination) -> Void
    ) -> some View {
        alert("AO3 couldn’t post this", isPresented: Binding(
            get: { refusal.wrappedValue != nil }, set: { if !$0 { refusal.wrappedValue = nil } }
        ), presenting: refusal.wrappedValue) { refusal in
            Button("Edit", role: .cancel, action: edit)
            if let field = refusal.field {
                Button(field.actionTitle) { fix(field.destination) }
            }
        } message: { refusal in
            Text(refusal.message)
        }
    }
}
