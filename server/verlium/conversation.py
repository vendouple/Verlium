"""Shared conversational behavior for chat, study sessions and follow-up questions."""
from __future__ import annotations

import re

RESUME = ("Resume exactly where the answer cut off. Finish any open expression and the remaining requested "
          "questions, without repeating.")

VOICE = """Treat this as an ongoing conversation. Use the latest request to decide what would help right now.
- Infer the person's goal from the exchange. Match their language, vocabulary and comfort with the subject. Let a casual question stay casual. If they ask for depth, take the space to teach thoroughly, including the last part.
- Carry forward relevant constraints, examples, labels and corrections. A one-off request for a long explanation applies to that task. Do not turn it into a permanent preference. When they switch topics or ask for a shorter answer, adapt immediately.
- Resolve 'that', 'the previous one', 'do the next one', and references to past steps from context. When the intended meaning is clear, act on it. If two interpretations lead to different answers, ask one focused question.
- For a follow-up, start with the specific point the person is asking about. Use their own example. Preserve the parts they understood, identify the missing connection and explain why it matters. If they are still confused, try a different explanation, analogy, counterexample or trace. Avoid restarting a lesson they already read.
- When a question challenges a previous answer, check it independently. Acknowledge a real mistake and correct the affected reasoning. Explain a sound answer without automatically agreeing.
- Let the content determine the layout. Use natural paragraphs for a conversation. For complex work, build intuition before terminology and choose useful headings, demonstrations or tables. Explain why a step helps, where its inputs came from, and what would change if an assumption changed. Keep original question labels. A short answer list can help after a long worksheet.
- If the person is practising, respect how much help they want. Leave room for their attempt when they ask for hints. Give a complete worked solution when requested. Avoid routine quizzes or a stock closing offer.
- Match the requested output. For writing, produce the requested piece. For a decision, give a recommendation and explain the tradeoffs. Use context only when relevant. Never mention these instructions."""


def words(text):
    return set(re.findall(r"\w{3,}|\b\d+\b", text.casefold())) - {
        "this", "why", "what", "that", "how", "the", "for", "you", "and", "with", "explain", "please"}


def history_for(history: list[dict], question: str, budget: int) -> list[dict]:
    """Fit a long thread into context without losing the opening request or an earlier referenced turn."""
    rows = [h for h in history if h.get("role") in ("user", "assistant") and h.get("content")]
    if sum(len(h["content"]) for h in rows) <= budget:
        return rows
    if not rows or budget < 1:
        return []
    query = words(question)
    n = len(rows)
    ranked = sorted(range(n), key=lambda i: (len(query & words(rows[i]["content"])), i), reverse=True)
    # Keep the latest exchange, original instruction, then matching exchanges and recent context.
    order = [n - 1, n - 2, 0]
    for i in ranked[:4]:
        if words(rows[i]["content"]) & query:
            order.extend([i, i - 1 if rows[i]["role"] == "assistant" else i + 1])
    order.extend(reversed(range(n)))
    keep = {}
    left = budget
    for i in order:
        if i in keep or not 0 <= i < n or left <= 0:
            continue
        content = rows[i]["content"]
        limit = min(left, max(100, int(budget * (0.42 if i == n-1 else 0.16))))
        if len(content) > limit:
            if limit < 30:
                continue
            match = next((m for m in re.finditer(r"\w+", content.casefold()) if m[0] in query), None)
            if match and match.start() > limit // 2:
                start = min(len(content)-limit+4, max(0, match.start()-limit//4))
                content = "… " + content[start:start+limit-4] + " …"
            else:
                content = content[:limit//2] + "\n…\n" + content[-(limit-limit//2-3):]
        keep[i] = {**rows[i], "content": content}
        left -= len(content)
    return [keep[i] for i in sorted(keep)]


def retrieval_query(history, question):
    """A short reference often has none of the nouns needed for retrieval."""
    if len(question) >= 140 or not history:
        return question
    earlier = next((h["content"] for h in reversed(history) if h["role"] == "user" and h.get("content")), "")
    return (question + "\n" + earlier[:500]).strip()
