#!/usr/bin/env python3
"""Writes the unsigned "Send to meowGram" Shortcut.

iPhones only take signed files, and only a Mac can sign one:

    python3 client/shortcut/build.py /tmp/unsigned.shortcut
    shortcuts sign --mode anyone --input /tmp/unsigned.shortcut \
        --output client/web/send-to-meowgram.shortcut

The file holds no address and no key: each person pastes their setup code, which
is "<server address>#<key>", into its text box. Apple's import questions would ask
for it, but on macOS 27 that dialog came back for ever (2026-12-31). The server
side is server/internal/handler/share.go.
"""
import plistlib
import sys
import uuid

MARK = "\ufffc"  # stands for a variable inside text


def uid(name):
    """The same file on every run."""
    return str(uuid.uuid5(uuid.NAMESPACE_URL, "meowgram-shortcut/" + name)).upper()


def output(name):
    return {"Type": "ActionOutput", "OutputUUID": uid(name), "OutputName": name}


REPEAT_ITEM = {"Type": "Variable", "VariableName": "Repeat Item"}
SHARED = {"Type": "ExtensionInput"}


def attach(value):
    return {"Value": value, "WFSerializationType": "WFTextTokenAttachment"}


def text(*parts):
    """Text with variables in it."""
    string, ranges = "", {}
    for part in parts:
        if isinstance(part, dict):
            ranges["{%d, 1}" % len(string)] = part
            part = MARK
        string += part
    return {
        "Value": {"string": string, "attachmentsByRange": ranges},
        "WFSerializationType": "WFTextTokenString",
    }


def headers(**items):
    return {
        "Value": {
            "WFDictionaryFieldValueItems": [
                {"WFItemType": 0, "WFKey": text(key.replace("_", "-")), "WFValue": value}
                for key, value in items.items()
            ]
        },
        "WFSerializationType": "WFDictionaryFieldValue",
    }


ACTIONS = []


def do(action, name=None, **parameters):
    if name:
        parameters.update(UUID=uid(name), CustomOutputName=name)
    ACTIONS.append({
        "WFWorkflowActionIdentifier": "is.workflow.actions." + action,
        "WFWorkflowActionParameters": parameters,
    })


def value_of(key, source, name):
    do("getvalueforkey", name, WFInput=attach(output(source)),
       WFGetDictionaryValueType="Value", WFDictionaryKey=key)


def stop_without(name, answer):
    """Shows the server's reason and stops if the answer lacks a value."""
    group = uid("if " + name)
    do("conditional", GroupingIdentifier=group, WFControlFlowMode=0, WFCondition=101,
       WFInput={"Type": "Variable", "Variable": attach(output(name))})
    value_of("message", answer, "Reason for " + name)
    do("alert", WFAlertActionTitle="Not sent", WFAlertActionCancelButtonShown=False,
       WFAlertActionMessage=text(output("Reason for " + name)))
    do("exit")
    do("conditional", GroupingIdentifier=group, WFControlFlowMode=2)


do("comment", WFCommentActionText="Replace the text in the box below with your setup code "
   "from meowGram, then close this. Nothing else needs changing.")
do("gettext", "Setup code", WFTextActionText="Paste your setup code here")
do("conditional", GroupingIdentifier=uid("if set up"), WFControlFlowMode=0, WFCondition=999,
   WFConditionalActionString="#", WFInput={"Type": "Variable", "Variable": attach(output("Setup code"))})
do("alert", WFAlertActionTitle="Not set up yet", WFAlertActionCancelButtonShown=False,
   WFAlertActionMessage="Open the Shortcuts app, edit Send to meowGram and paste your setup "
   "code into the text box at the top.")
do("exit")
do("conditional", GroupingIdentifier=uid("if set up"), WFControlFlowMode=2)
# Without this, a run with nothing to send would still say "Sent".
do("conditional", GroupingIdentifier=uid("if shared"), WFControlFlowMode=0, WFCondition=101,
   WFInput={"Type": "Variable", "Variable": attach(SHARED)})
do("alert", WFAlertActionTitle="Nothing to send", WFAlertActionCancelButtonShown=False,
   WFAlertActionMessage="In Photos, pick photos or videos, tap Share, then Send to meowGram.")
do("exit")
do("conditional", GroupingIdentifier=uid("if shared"), WFControlFlowMode=2)

do("text.split", "Code parts", text=attach(output("Setup code")),
   WFTextSeparator="Custom", WFTextCustomSeparator="#")
do("getitemfromlist", "Address", WFInput=attach(output("Code parts")), WFItemSpecifier="First Item")
do("getitemfromlist", "Key", WFInput=attach(output("Code parts")), WFItemSpecifier="Last Item")

do("downloadurl", "Chats answer", WFURL=text(output("Address"), "/api/share/chats"),
   WFHTTPMethod="GET", ShowHeaders=True, WFHTTPHeaders=headers(Authorization=text("Bearer ", output("Key"))))
value_of("chats", "Chats answer", "Chats")
stop_without("Chats", "Chats answer")
do("choosefromlist", "Chat", WFInput=attach(output("Chats")), WFChooseFromListActionPrompt="Send to")
do("urlencode", "Chat name", WFInput=text(output("Chat")), WFEncodeMode="Encode")

do("repeat.each", GroupingIdentifier=uid("repeat"), WFControlFlowMode=0, WFInput=attach(SHARED))
do("downloadurl", "Sent answer", WFURL=text(output("Address"), "/api/share"),
   WFHTTPMethod="POST", ShowHeaders=True,
   WFHTTPHeaders=headers(Authorization=text("Bearer ", output("Key")),
                         X_Meowgram_Chat=text(output("Chat name"))),
   WFHTTPBodyType="File", WFRequestVariable=attach(REPEAT_ITEM))
value_of("id", "Sent answer", "Message")
stop_without("Message", "Sent answer")
do("repeat.each", GroupingIdentifier=uid("repeat"), WFControlFlowMode=2)
do("notification", WFNotificationActionTitle="meowGram", WFNotificationActionSound=False,
   WFNotificationActionBody=text("Sent to ", output("Chat")))

WORKFLOW = {
    "WFWorkflowName": "Send to meowGram",
    "WFWorkflowActions": ACTIONS,
    "WFWorkflowImportQuestions": [],
    # In the share menu, for photos and videos only.
    "WFWorkflowTypes": ["ActionExtension"],
    "WFWorkflowInputContentItemClasses": ["WFImageContentItem", "WFAVAssetContentItem"],
    "WFWorkflowOutputContentItemClasses": [],
    "WFWorkflowHasShortcutInputVariables": True,
    "WFWorkflowIcon": {"WFWorkflowIconStartColor": 2071128575, "WFWorkflowIconGlyphNumber": 59511},
    "WFWorkflowClientVersion": "2607.0.3",
    "WFWorkflowMinimumClientVersion": 900,
    "WFWorkflowMinimumClientVersionString": "900",
}

if __name__ == "__main__":
    with open(sys.argv[1], "wb") as file:
        plistlib.dump(WORKFLOW, file)
