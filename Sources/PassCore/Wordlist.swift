/// Words for `PassphraseGenerator`: common, concrete, easy to type, 3 to 9 lowercase letters,
/// no duplicates. Each word adds log2(count) bits (about 10.6 for 1566 words), so the default of
/// seven words gives about 74 bits. Written for this project (no third-party list).
public enum Wordlist {
    public static let words: [String] = source.split(separator: " ").map(String.init)

    private static let source = """
able absorb acid acorn acre across actor adapt adjust admit adobe adult advice afford afraid again
agent agile agree ahead aim aisle alarm album alert algae alien alive alley allow almond alpha
alpine amaze amber amend amount ample anchor anger angle animal ankle annex annual answer antler
anvil apart apple april apron arch arctic arena argue armor army aroma arrive arrow art artist ash
aside asleep aspen assist atlas atom attend attic audio aunt autumn avenue avocado avoid awake award
aware axis bacon badge badly bagel bake baker balance balcony ball bamboo banana band banjo bank
banner barely barley barn barrel basic basil basin basket batch bath battle beach beacon bead beagle
beam bean bear beard beaver become bedroom beech beef beetle before begin behave bell belong belt
bench berry beyond bicycle bike binary binder birch bird biscuit bishop bison bitter blade blank
blanket blaze blend blink bliss block bloom blossom blue blush board boat bobcat body boil boldly
bolt bonfire bonnet bonus book boost boot border borrow bottle boulder bounce bowl box bracket brain
branch brass brave bread breeze brick bridge brief bright brisk broad brook broom brother brown
brush brutal bubble bucket buckle budget buffalo bugle build bulb bundle bunny burger burrow bus
bush busy butter button buyer cabin cable cactus cadet cafe cage cake calf calm calmly camel camera
camp canal candid candle candy cane canoe canvas canyon cape capital captain car caramel carbon card
careful cargo carpet carrot cart carve case cash castle casual cat catalog catch cattle cause cave
cedar celery cellar cello cement center cereal certain chain chair chalk champion change channel
chapter charm chart chase cheap cheek cheer cheese chef cherry chess chest chick chief child chimney
chin chip choose chorus chunk cider cinema circle circus citizen city civic claim clam clap clarity
clay clean clerk clever click cliff climb clinic clock close closet cloth cloud clover clown club
cluster coach coast coastal cobalt cocoa coconut code coffee coin collar collect color combine comet
comfort comic common compass comply concert confirm connect cook cookie copper copy coral cord corn
corner cosmos cotton couch cougar count country couple course cousin cover coyote cozy crab cradle
craft crane crater crayon cream create credit creek crew cricket crisp crop crowd crown crumb crust
crystal cube cuckoo cup curious curtain curve cushion custom cute cycle cypress daily daisy damp
dance dashing dawn decent decide deck deep deer define degree delight delta dense dentist depend
depot depth desert deserve design desk detail devote dial diamond diary dinner direct dish dizzy
dock doctor dodge dolphin domain donkey door double dough dove dragon drama drawer dream dress drift
drill drink drive drum duck dune dust duty dwarf eager eagle early earth easel east easy echo
eclipse edge edit editor eel effect effort egg eight elbow elder elegant elephant elevator elite elk
elm embark ember emblem emerge empty enable endless energy engine enjoy enter entry envoy epic equal
equip era errand escape essay estate ethics event evolve exact exam excite exit expand expert
explore extra fable fabric face factor fade fair fairy faith falcon family famous fancy farm fashion
fast father feast feather fence fern ferry festival fetch fiber fiddle field fiery fig figure filled
film filter final finch finger finish fire firm fish fixed flag flame flannel flash flask fleet
flexible flight flint float flock floor flour flower fluffy fluid flute foam focus fog folder follow
fond forest fork form formal fort fortune forward fossil fountain fox frame freckle fresh friend
frog frost frozen fruit fudge fuel fun funnel funny fur future gadget galaxy gallon game garage
garden garlic garment gate gather gaze gazelle gecko gem general gentle giant gift giggle ginger
giraffe glacier glad glass glide globe glossy glove glow glue goat gold golden golf goose gopher
gorilla gospel grace grain grand granite grape graph grass grateful gravel gravity gravy great green
greet grid grill grin grocery ground group grove grow guard guava guest guide guitar gull gym habit
hall hammer hammock hamster hand happy harbor hard harmony harp harvest hat hatch hawk hazel head
health heart heavy hedge heel height helmet helpful herb hero heron hickory hidden highway hill
hinge hippo history hobby hockey hollow honest honey hood hook hope horizon horn horse hotel hour
house humble hummus humor hungry hunter hurdle hurry husky hut ice icicle icon idea ideal igloo
ignite image imagine immune impact improve inch include index indoor infant inform ink inlet inner
inquire insect insight inspire intact invent invite island ivory ivy jacket jaguar jam jar jasmine
jaw jazz jeans jelly jersey jet jewel job jockey join joke jolly journal journey joy judge juggle
juice jumbo jumpy jungle junior jury kale kayak keen keeper kennel kettle key kick kid kidney kind
kindly king kingdom kiosk kite kitten kiwi knack knee knife knight knot koala label lace ladder lake
lamb lamp lane lantern laptop large laser latch laundry lava lavish lawful lawn layer leaf lean
learn ledge legend lemon lemony lend lens lentil leopard letter level lever library lilac lily lime
linen lion liquid list little lively lizard llama loaf lobby lobster local locket lodge loft logic
lotus lounge loyal lucid lucky lumber lunar lunch lyric machine magenta magic magnet maize major
mango manor maple marble march margin marina market marsh mask matter meadow medal mellow melody
melon member memo mentor menu merit merry mesa metal meter middle mighty mild milk mill mineral
mingle minute mirror mist mitten model modern modest molar moment monkey month moose morning mosaic
moss motel moth motion motor mound mountain mouse mouth movie moving muffin mule mural museum music
mustard mutual myth nail napkin narrow nation native nature navigate navy neat neck needle neon
nephew nerve nest net nickel niece nifty night nimble noble noodle north nose note noted novel
number nurse nutmeg nylon oak oasis oat oblige occur ocean octave offer office olden olive omega
onion opal open opera optimal orange orbit orchard orchid orderly organ organic origin osprey otter
ounce outdoor outfit oval oven owl owner oxygen oyster pace paddle page paint palace palm panda
panel panther paper parade parcel park parrot party pasta paste patch path patient patio pattern
peace peach peanut pear pebble pecan pedal pelican pencil penguin pepper perch perfect person pest
petal phone photo piano pickle picnic picture pie pier pigeon pillow pilot pine pink pioneer pipe
pistachio pitch pizza plain planet plank plant plate player plaza plenty plot plucky plum plume
pocket poem point polar pole polish polite pond ponder pony poodle popcorn poplar porch port potato
pottery pouch powder prairie prism prize program proof proper proud prune public puddle pulse pump
pumpkin punch pupil puppy purple puzzle pyramid quail quaint quartz queen quest quick quiet quill
quilt quiz quote rabbit raccoon race radar radiant radio radish raft rail rain rainbow raisin rake
rally ranch range rapid raven razor reader ready recipe record reef refine region relax relay rely
remedy remote renew repair reply rescue resort reveal reward rhythm ribbon rice rich ridge rifle
rigid ring ripe ripple river road robin robot robust rocket rocky rodeo roof room rooster root rope
rose rosy rotate rough route rover royal ruby rudder rug rugged ruler rumble runway rural rustic
saddle safari safe saga sage sail salad salmon salon salt salty sample sand sandal satin sauce
saucer sausage savvy scale scarf scene scenic school science scooter score scout screen script sea
seal season seat second secret seed select serene settle shadow shampoo shape shark shelf shell
shelter shield shiny ship shirt shoe shore shovel shrimp shrub signal silk silver simple sincere
singer siren sister skate sketch ski skill skirt sky slate sled sleek sleeve slender slice slope
smile smoke smooth snack snail snake snappy sneaker snow snug soap soccer social socket sofa soil
solar soldier solid sonnet sound soup south spare spark sparrow speedy spice spicy spider spinach
spiral splash sponge spoon sport spring sprout spruce square squid squirrel stable stadium staff
stage stairs stamp star statue steady steam steel stem step stew stick stone stool storm story stove
straw stream street string studio sturdy subtle sudden sugar suit summer summit sun sunny sunset
super supper sure surf swamp swan swanky sweater sweet swift swing symbol syrup table tablet taco
tactful tail tailor talent tame tango tank tape target task tasty taxi tea teacher team teapot
temple tender tennis tent term thimble thistle thread thrive throne thumb thunder ticket tide tidy
tiger timber timely tin tiny toast toffee token tomato tomb tongue tool tooth topaz topical torch
tornado tortoise tough towel tower town toy track tractor trade trail train tranquil travel tray
treasure tree trench trendy trial tribe trolley trophy truck true trumpet trunk trusty tulip tuna
tunnel turkey turnip turtle tutor tweed twig twin umbrella uncle union unique unit universe upbeat
upper urban urgent useful usher utensil vacuum valley valve van vanilla vapor vase vast vault velvet
vendor venture verse vessel vest video view village vine violet violin visa visit vista vivid voice
volcano voyage wacky wafer wagon waist walnut walrus wand warden wardrobe warm wasp watch water wave
wavy wax wealth wealthy weasel weather weaver wedge week whale wheat wheel whisker whistle whole
widget wild willow window windy wing winter wire wisdom wise witty wizard wolf wombat wonder wood
wool word worker world worm woven wreath wren wrist writer yacht yak yard yarn year yearly yellow
yeti yogurt yolk young yoyo zany zebra zero zest zesty zinc zipper zone zoo
""".replacingOccurrences(of: "\n", with: " ")
}
