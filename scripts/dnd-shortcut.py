#!/usr/bin/env python3
"""Writes the unsigned shortcut behind the Do Not Disturb toggle ("on" as input turns it on, anything
else off). Sign it into Support/ after a change (needs an iCloud account):

  python3 scripts/dnd-shortcut.py /tmp/dnd.shortcut
  shortcuts sign --mode anyone -i /tmp/dnd.shortcut -o "Support/Lamba DND.shortcut"
"""
import plistlib
import sys

g="7C0E3A54-3E0B-4B53-9B2B-5D1F6A0C11A1"
focus={"Identifier":"com.apple.donotdisturb.mode.default","DisplayString":"Do Not Disturb"}
def dnd(on): return {"WFWorkflowActionIdentifier":"is.workflow.actions.dnd.set","WFWorkflowActionParameters":{"Enabled":1 if on else 0,"AssertionType":"Turned Off","FocusModes":focus}}
def cond(mode,**k): return {"WFWorkflowActionIdentifier":"is.workflow.actions.conditional","WFWorkflowActionParameters":dict(GroupingIdentifier=g,WFControlFlowMode=mode,**k)}
text="5E6B1C0E-52B4-4C43-8E0B-2F0B7B0E3D55"
# The input arrives as a file; "If" compares only text.
gettext={"WFWorkflowActionIdentifier":"is.workflow.actions.gettext","WFWorkflowActionParameters":{"UUID":text,"WFTextActionText":{"Value":{"string":"\ufffc","attachmentsByRange":{"{0, 1}":{"Type":"ExtensionInput"}}},"WFSerializationType":"WFTextTokenString"}}}
# Without it the input text is the result, and Shortcuts asks to share that.
nothing={"WFWorkflowActionIdentifier":"is.workflow.actions.nothing","WFWorkflowActionParameters":{}}
inp={"Type":"Variable","Variable":{"Value":{"OutputUUID":text,"Type":"ActionOutput","OutputName":"Text"},"WFSerializationType":"WFTextTokenAttachment"}}
w={"WFWorkflowActions":[gettext,cond(0,WFInput=inp,WFCondition=99,WFConditionalActionString="on"),dnd(True),cond(1),dnd(False),cond(2),nothing],
"WFWorkflowClientVersion":"2607.0.2","WFWorkflowMinimumClientVersion":900,"WFWorkflowMinimumClientVersionString":"900",
"WFWorkflowHasShortcutInputVariables":True,"WFWorkflowIcon":{"WFWorkflowIconStartColor":431817727,"WFWorkflowIconGlyphNumber":59765},
"WFWorkflowImportQuestions":[],"WFWorkflowInputContentItemClasses":["WFStringContentItem","WFGenericFileContentItem"],"WFWorkflowOutputContentItemClasses":[],"WFWorkflowTypes":[],"WFWorkflowHasOutputFallback":False}
plistlib.dump(w,open(sys.argv[1],"wb"),fmt=plistlib.FMT_BINARY)
