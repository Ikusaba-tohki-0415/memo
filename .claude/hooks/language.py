"""Stop hook: a reply is written in the language of the person's last request. When the request was Japanese and the
reply that ends the turn is mostly English prose, the agent is sent back once to write it in Japanese. Code, paths and
URLs do not count either way. memo-check's checkReplyLanguage plays the English replies the owner had to answer with
"日本語で" through it."""
import json, re, sys

JAPANESE = re.compile(r"[぀-ヿ一-鿿！-｠]")


def prose(text):
    text = re.sub(r"```.*?```", " ", text, flags=re.S)
    text = re.sub(r"`[^`]*`", " ", text)
    return re.sub(r"https?://\S+|(?:~|/)[\w./@-]+", " ", text)


def letter_counts(text):
    body = prose(text)
    japanese, words = len(JAPANESE.findall(body)), len(re.findall(r"[A-Za-z]{2,}", body))
    return japanese, words


def is_english(text):
    japanese, words = letter_counts(text)
    return words >= 8 and japanese / (japanese + words) < 0.3


def is_japanese(text):
    japanese, words = letter_counts(text)
    return japanese > 0 and japanese / (japanese + words) >= 0.3


def texts(entry):
    content = entry.get("message", {}).get("content", [])
    if isinstance(content, str):
        return content
    return "\n".join(c.get("text", "") for c in content if isinstance(c, dict) and c.get("type") == "text")


def last_texts(event):
    """The last request the person typed and the last reply, from the transcript. A tool result is not a request."""
    request = reply = ""
    try:
        with open(event.get("transcript_path", "")) as transcript:
            for line in transcript:
                entry = json.loads(line)
                if entry.get("type") in ("user", "assistant") and not entry.get("isMeta") and texts(entry):
                    if entry["type"] == "user":
                        request = texts(entry)
                    else:
                        reply = texts(entry)
    except (OSError, ValueError):
        pass
    if isinstance(event.get("last_assistant_message"), str):
        reply = event["last_assistant_message"]
    return request, reply


if __name__ == "__main__":
    event = json.load(sys.stdin)
    request, reply = last_texts(event)
    if not event.get("stop_hook_active") and is_japanese(request) and is_english(reply):
        print(json.dumps({"decision": "block", "reason": "The request was written in Japanese: write this reply again in Japanese. Code, commits and PR text stay in English."}))
