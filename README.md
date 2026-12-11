# 🐲 **MobInfo2 Enhanced** (Vanilla 1.12.1)

> [!IMPORTANT]
> **MobInfo2 Enhanced** requires [**ClassicAPI**](https://github.com/brues-code/ClassicAPI) in order to function.
> 
Skeeve & Dizzarian's MobInfo2 for World of Warcraft 1.12.1 with the following enhancements/changes/additions:

 - [**ClassicAPI**](https://github.com/brues-code/ClassicAPI) implementation which records mobs, locations and items as IDs rather than names
 - player databases can be shared regardless of the locale they were recorded on, for example a database recorded on a German client will work on an English client
 - reduced SavedVariable filesize
 - fixes an issue with the old version of the addon where mob drops were ignored if they were similar, for example if a Rabid Dire Wolf dropped just a Lean Wolf Flank, further Rabid Dire Wolf similar drops would not be recorded for a while
 - mob item drops are sorted by rarity and drop chance in the tooltip
 - removed the item value database as the addon now gets an item's sellPrice from ClassicAPI's C_Item.GetItemInfo(itemInfo)
 - quest items are no longer counted in a mob's overall item drop count and percentage calculation; they are now listed in a similar fashion to Tailoring and Skinning items, at the bottom of the mob's drop list and have a yellow exclamation mark prefix; items that start quests receive two exclamation marks
 - item suffixes (of the Tiger, of the Monkey etc) are no longer listed and just the base item itself is shown on the mob's drop list; should help to prevent the mob tooltip from getting too cluttered
 - addon records up to 4 locations for mobs now; should be useful for the Emerald Dragons and several other mobs
 - legendary items are now listed in the Loot Quality Overview line in the tooltip
 - added option to abbreviate health and mana values
 - added option to filter item rarities on mob tooltips
 - added Rare mob filter to the Mob List in the Search tab
 - full item tooltip is now shown on the Item List in the Search Tab
 - Total Mob Value, Average Item Value & Loot Quality Overview are now calculated on the fly and are no longer written to the SavedVariable
 - mob & player health data recording can be toggled off
 - player health, when the option to permanently record it is enabled, is saved using the player's GUID instead of name; this means that health values survive even after a player has done a name change
 - added toggleable minimap button
 - added slider for the number of mob tooltips ranging from 30 to 80 lines; ClassicAPI uncaps the number of lines a tooltip can display, so this option can be useful to prevent the mob's tooltip from taking up the way too much space
 - multiple other miscellaneous/under the hood/too minor to list changes
 - [**pfUI**](https://github.com/brues-code/pfUI) support

The addon comes with a database that can be imported by going to the Database tab of the options menu.

Old databases will still work with the Enhanced version. The addon will migrate almost everything and upgrade it to the new version. The only values which will not survive migration are Player Health and Mob Location, but those shouldn't be such a big deal. 

> [!IMPORTANT]
> Since the Enhanced version uses mob IDs, old databases will import the mob names as there's no way to resolve the name to ID conversion without encountering the mob in-game. Mobs will be listed as "?" in the Mob List until encountered normally at which point the name to ID conversion will take place. If you use [**pfQuest**](https://github.com/brues-code/pfQuest), then name to ID conversions will happen immediately upon database migration or if the MI2 has detected mob names instead of IDs in its SavedVariable, as the addon will scan pfQuest's locale appropriate `units.lua`.
>

# **MobInfo2 Browser Enhanced** 

Chester & Skeeve's MobInfo2 Browser has been updated and enhanced to work with the new MobInfo2 version. It is completely optional and serves as a way to easier view your MI2 database.

## 👨‍💻 **Authors**

Original addon: Skeeve & Dizzarian;

Enhanced version: Drakensangs

## 📸 **Screenshots**

<img width="429" height="893" alt="mi21" src="https://github.com/user-attachments/assets/3e04f61f-c997-4275-b3e1-ec5e942327d0" />
<img width="378" height="681" alt="mi22" src="https://github.com/user-attachments/assets/866ed616-187e-4a66-84df-42519f1b69cc" />
<img width="485" height="828" alt="mi23" src="https://github.com/user-attachments/assets/c8b3559f-0253-49a9-9338-eb07ca0c99ed" />
<img width="459" height="1393" alt="mi25" src="https://github.com/user-attachments/assets/3c3330be-761a-4088-a021-88949fe7079d" />
<img width="372" height="534" alt="mi24" src="https://github.com/user-attachments/assets/f7eebe23-976d-4fe7-87d8-5fdcbb25386b" />
<img width="404" height="785" alt="mi26" src="https://github.com/user-attachments/assets/12068211-1538-4a48-8c91-295957e7b79b" />
<img width="575" height="1394" alt="mi27" src="https://github.com/user-attachments/assets/a0329558-d533-40d1-aee8-ee0238862715" />
<img width="1381" height="1091" alt="mi28" src="https://github.com/user-attachments/assets/84dda6fc-4eb8-49d4-a290-9d48df1658de" />
<img width="1381" height="1089" alt="mi29" src="https://github.com/user-attachments/assets/1e642e30-11d1-4316-bdf0-8fda51b29d39" />
<img width="1380" height="1085" alt="mi291" src="https://github.com/user-attachments/assets/5cb747a9-7cae-4998-977e-bcdf4568ba59" />
<img width="1458" height="913" alt="MI2B" src="https://github.com/user-attachments/assets/3a7ee28e-8dc8-4e10-8c9e-d3bb9646a028" />

