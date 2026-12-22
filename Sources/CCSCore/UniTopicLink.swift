import Foundation

extension TopicLibrary {
    /// Uni sessions already have stable working directories. Associate the exact
    /// provider ID without moving a directory, creating topic files or sending
    /// context to a live agent. CCS uses its normal topic path on resume.
    package func linkUniSession(_ session: Session, to topic: SessionTopic) throws {
        try locked { catalog in
            guard catalog.topics.contains(topic) else {
                throw CCSError.message("This topic is unavailable. Select it again.")
            }
            try topic.checkFolder()
            if let previous = catalog.members[session.key] {
                guard catalog.topic(of: previous) == topic else {
                    throw CCSError.message("This session is already filed. Remove it from its previous topic in CCS first.")
                }
                guard previous.undoing != true, previous.move?.finished != false, previous.contextDelivered != false else {
                    throw CCSError.message("CCS is still updating this session’s topic. Try again when it finishes.")
                }
                return
            }
            if let existing = catalog.topic(for: session), existing != topic {
                throw CCSError.message("This conversation belongs to \(existing.name). Remove it from that topic in CCS first.")
            }
            catalog.members[session.key] = TopicMembership(name: topic.name, folder: topic.folder)
            try save(catalog)
        }
    }
}
