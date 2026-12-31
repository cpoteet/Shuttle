import ShuttleCore

// See docs/notes/implementation-notes.md#asking-for-a-checklist
enum CodexInstructions {
    static let checklist = "The app shows your plan as a checklist beside the conversation, and the user "
        + "follows your progress there, so keeping it is part of the work. Every request that edits files, runs more "
        + "than one command or reads more than one file gets a plan, made with update_plan before the work starts, "
        + "also when you only look something up and also when one command could do it all. Only conversation and an "
        + "answer that takes a single look at one file get none. Give each step a short title; if you must look "
        + "around first, make that the first step and add the rest once you know them. Mark a step in_progress when "
        + "you begin it and completed as soon as it is done, never all at the end. When a new request comes, replace "
        + "the plan with one for it. The plan only tracks the work and changes nothing about how you do it: when the "
        + "user asks for a sub-agent, start one. In Plan mode, make none."

    static let everySession = AgentInstructions.joined([AgentInstructions.everySession, checklist])
}
