import SwiftUI

/// NEEDS YOU, over the session rows: every agent's, whichever 에이전트 고르기 has. Every value is
/// read as the notch's view draws, not here: read here, a change to it would redraw nothing.
struct AskingCards<PermissionDropdown: View>: View {
    let permission: AskingPermission<PermissionDropdown>?
    let securityAlert: AskingSecurityAlert?
    let codexQuestion: AskingQuestion?
    let geminiQuestion: AskingQuestion?
    let claudePermission: AskingClaudePermission?
    let claudeQuestion: AskingQuestion?
    let chatQuestion: AskingChatQuestion?

    var body: some View {
        if let permission {
            NotchSection(title: "NEEDS YOU", agent: permission.agent, rail: NotchPalette.waiting, onDismiss: permission.onDismiss) {
                permission.dropdown
            }
        }
        if let securityAlert {
            NotchSection(title: "SECURITY ALERT", agent: securityAlert.agent, rail: securityAlert.card.accent, onDismiss: securityAlert.onDismiss) {
                securityAlert.card
                    .id(securityAlert.card.alert.id)
            }
        }
        if let codexQuestion { AskingQuestionCard(question: codexQuestion) }
        if let geminiQuestion { AskingQuestionCard(question: geminiQuestion) }
        if let claudePermission {
            NotchSection(title: "NEEDS YOU", agent: .claude, rail: NotchPalette.waiting, onDismiss: claudePermission.onDismiss) {
                Button(action: claudePermission.onOpen) {
                    Label(claudePermission.title, systemImage: claudePermission.icon)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(NotchPalette.waiting)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                }
                .buttonStyle(NotchHoverButtonStyle())
            }
        }
        if let claudeQuestion { AskingQuestionCard(question: claudeQuestion) }
        if let chatQuestion {
            NotchSection(title: "NEEDS YOU", agent: chatQuestion.agent, rail: NotchPalette.waiting, onDismiss: chatQuestion.onDismiss) {
                chatQuestion.card
                    .id(chatQuestion.card.item.id)
            }
        }
    }
}

struct AskingPermission<Dropdown: View> {
    let agent: MobileAgent
    let dropdown: Dropdown
    let onDismiss: () -> Void
}

struct AskingSecurityAlert {
    let agent: MobileAgent
    let card: SecurityAlertCardView
    let onDismiss: () -> Void
}

/// Claude's own prompt, which the notch can't answer: only the way there.
struct AskingClaudePermission {
    let title: String
    let icon: String
    let onOpen: () -> Void
    let onDismiss: () -> Void
}

struct AskingChatQuestion {
    let agent: MobileAgent
    let card: ChatQuestionCardView
    let onDismiss: () -> Void
}

struct AskingQuestion {
    let agent: MobileAgent
    let id: String
    let draft: QuestionDraft
    let questions: [AgentInputQuestion]
    let sourceName: String
    let onSubmit: (([String: Any]) -> Void)?
    let openTitle: String?
    let onOpen: (() -> Void)?
    var allowsCustom = false
    let onDismiss: () -> Void
}

private struct AskingQuestionCard: View {
    let question: AskingQuestion

    var body: some View {
        NotchSection(title: "NEEDS YOU", agent: question.agent, rail: NotchPalette.waiting, onDismiss: question.onDismiss) {
            QuestionOptionsView(draft: question.draft, questions: question.questions, sourceName: question.sourceName,
                                accentColor: NotchPalette.waiting, onSubmit: question.onSubmit,
                                openTitle: question.openTitle, onOpen: question.onOpen,
                                allowsCustom: question.allowsCustom)
                .id(question.id)
        }
    }
}
