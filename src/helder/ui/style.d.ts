// StyleProps for TypeScript programs: each property as markup's attribute
// writes it (`'row'`, `'0 12'`, `'#3b82f6'`, `'scale(0.97)'`) or as a
// number, parsed once where helder takes the style (helder.ui.Attrs.props:
// style={...}, a look's recipes). Its names are markup's style attributes,
// helder.view.Vocabulary.STYLES (the typescript lane checks they match).
// Then a part's style with its states (PartStyle), the looks' recipes
// (helder.ui.controls.Recipe), their patches, and the variants a patch adds
// to its look (Look.with's types).
import type {View} from 'helder/view';
import type {Color, Refs, Tokens, ButtonProps, CheckboxProps, SwitchProps} from './index';

// a length: points, or a string as CSS writes one ('50%', 'auto', '12px')
export type Length = number | string;

// a layer of a shadow (CSS's box-shadow, text-shadow: the first on top)
export type Shadow = {x: number; y: number; blur?: number; spread?: number; color: Color; inset?: boolean};

// drawn outside the border box (offset further out), solid unless said
export type Outline = {width: number; color: Color; style?: Lines; offset?: number};

type Align = 'auto' | 'start' | 'end' | 'center' | 'stretch' | 'baseline' | 'flex-start' | 'flex-end';
type Distribute = 'start' | 'end' | 'center' | 'space-between' | 'space-around' | 'space-evenly' | 'normal' | 'flex-start' | 'flex-end';
type Lines = 'solid' | 'dashed' | 'dotted';

export type StyleProps = {
	display?: 'flex' | 'none' | 'grid' | 'block';
	flexDirection?: 'column' | 'row' | 'column-reverse' | 'row-reverse';
	flexWrap?: boolean | 'wrap' | 'nowrap' | 'wrap-reverse';
	alignItems?: Align;
	alignSelf?: Align;
	justifyContent?: Distribute;
	alignContent?: Distribute | 'stretch';
	flexGrow?: number;
	flexShrink?: number;
	flexBasis?: Length;
	// one for both, or the rows' then the columns' ('4 8')
	gap?: number | string;
	rowGap?: number;
	columnGap?: number;
	width?: Length;
	height?: Length;
	minWidth?: Length;
	minHeight?: Length;
	maxWidth?: Length;
	maxHeight?: Length;
	// one for all sides, or as CSS writes them ('0 12', [4, 8, 4, 8])
	padding?: number | string | number[];
	margin?: number | string | number[];
	borderWidth?: number | string | number[];
	borderColor?: Color;
	borderStyle?: Lines;
	borderRadius?: number | string | number[];
	background?: Color;
	shadows?: Shadow[];
	outline?: Outline;
	opacity?: number;
	overflow?: 'visible' | 'hidden' | 'clip' | 'scroll' | 'auto';
	position?: 'relative' | 'absolute' | 'sticky';
	top?: Length;
	right?: Length;
	bottom?: Length;
	left?: Length;
	zIndex?: number;
	color?: Color;
	fontSize?: number;
	fontWeight?: number | 'normal' | 'bold';
	fontFamily?: string;
	fontStyle?: 'normal' | 'italic';
	// a multiple of the font size
	lineHeight?: number;
	letterSpacing?: number;
	textAlign?: 'left' | 'center' | 'right' | 'justify';
	textWrap?: 'wrap' | 'nowrap' | 'balance';
	textOverflow?: 'clip' | 'ellipsis' | 'middle';
	lineClamp?: number;
	textDecoration?: 'none' | 'underline' | 'overline' | 'line-through' | (string & {});
	cursor?: 'auto' | 'default' | 'pointer' | 'text' | 'crosshair' | 'move' | 'not-allowed' | 'ew-resize' | 'ns-resize' | 'grab' | 'grabbing';
	pointerEvents?: 'auto' | 'none';
	direction?: 'ltr' | 'rtl';
	fontVariantNumeric?: string;
	aspectRatio?: number | string;
	scrollbarWidth?: 'auto' | 'thin' | 'none';
	justifyItems?: Align;
	justifySelf?: Align;
	gridTemplateColumns?: string;
	gridTemplateRows?: string;
	gridTemplateAreas?: string;
	gridAutoColumns?: string;
	gridAutoRows?: string;
	gridAutoFlow?: 'row' | 'column' | 'dense' | 'row dense' | 'column dense';
	gridColumn?: string | number;
	gridRow?: string | number;
	gridArea?: string;
	visibility?: 'visible' | 'hidden';
	userSelect?: 'auto' | 'none' | 'text' | 'all';
	textTransform?: 'none' | 'uppercase' | 'lowercase' | 'capitalize';
	wordSpacing?: number;
	overflowWrap?: 'normal' | 'break-word' | 'anywhere';
	wordBreak?: 'normal' | 'break-all' | 'keep-all';
	hyphens?: 'none' | 'manual' | 'auto';
	fontFeatureSettings?: string;
	order?: number;
	textDecorationColor?: Color;
	textDecorationThickness?: number;
	textUnderlineOffset?: number;
	fieldSizing?: 'fixed' | 'content';
	outlineStyle?: 'auto' | 'none' | Lines;
	scrollbarColor?: Color;
	scrollbarTrackColor?: Color;
	textShadow?: Shadow[];
	transform?: string;
	transformOrigin?: string;
	transition?: string;
	backgroundImage?: string;
	backgroundColor?: Color;
	// CSS's shorthands: grow, shrink and basis ('1', 'none', '2 0 40px'); the four insets
	flex?: number | string;
	inset?: number | string | number[];
};

// a part's states, and dark, under which its style changes (a later one's over an earlier's)
export type State = 'hover' | 'pressed' | 'focus' | 'disabled' | 'selected' | 'checked' | 'mixed' | 'placeholder' | 'dark';

// the states of its nearest ancestor marked group (a control's root: Node.group)
export type GroupState = Exclude<State, 'placeholder' | 'dark'>;

export type PartStyle = StyleProps & {[S in State]?: PartStyle} & {group?: {[S in GroupState]?: PartStyle}};

export type Parts<P extends string> = {[K in P]?: PartStyle};

// a control's parts' styles, each variant's and size's, its defaults
export type Recipe<P extends string> = Parts<P> & {
	variants?: {variant?: Record<string, Parts<P>>; size?: Record<string, Parts<P>>};
	defaults?: {variant?: string; size?: string};
};

export type ButtonRecipe = Recipe<'root' | 'icon' | 'label'>;
export type CheckboxRecipe = Recipe<'root' | 'box' | 'mark' | 'label'>;
export type SwitchRecipe = Recipe<'root' | 'track' | 'knob' | 'label'>;
export type PathBarRecipe = Recipe<'root' | 'segment' | 'segmentIcon' | 'separator' | 'overflow' | 'current' | 'field'>;

export type Accent = 'blue' | 'violet' | 'teal' | 'green' | 'amber' | 'orange' | 'red' | 'pink' | 'graphite';

// what Look.with takes: a density, an accent, tokens, a recipe per control
// (merged over the look's by part and state), a control's rendering
// replaced (behaviour and accessibility kept: Toggle, Press), an app's own
// parts (Look.part: a name each, its states its own)
export type LookPatch = {
	density?: 'comfortable' | 'compact';
	accent?: Accent;
	tokens?: Tokens;
	button?: (t: Required<Refs>) => ButtonRecipe;
	checkbox?: (t: Required<Refs>) => CheckboxRecipe;
	switch?: (t: Required<Refs>) => SwitchRecipe;
	pathbar?: (t: Required<Refs>) => PathBarRecipe;
	render?: {button?: (props: ButtonProps<any>) => View; checkbox?: (props: CheckboxProps<any>) => View; switch?: (props: SwitchProps<any>) => View};
	parts?: Record<string, (t: Required<Refs>) => PartStyle>;
};

type Names<R> = R extends Record<string, unknown> ? {[K in keyof R]: true} : {};
type Added<P, C extends string, A extends 'variant' | 'size'> = P extends {[k in C]: (t: any) => {variants?: {[a in A]?: infer R}}} ? Names<R> : {};

// the variants a patch adds, by control and axis (a look's V: Look<V>)
export type PatchVariants<P> = {
	button_variant: Added<P, 'button', 'variant'>;
	button_size: Added<P, 'button', 'size'>;
	checkbox_variant: Added<P, 'checkbox', 'variant'>;
	checkbox_size: Added<P, 'checkbox', 'size'>;
	switch_variant: Added<P, 'switch', 'variant'>;
	switch_size: Added<P, 'switch', 'size'>;
};

// a control's variant or size: the names its look's V gives the axis
export type Axis<V, K extends string> = V extends {[k in K]: infer A} ? keyof A & string : string;
